import Core
import Foundation
import Persistence

/// P8.11: a moment written in words, without the camera. Saved as `MediaType.text`, the body in `note`, the caption
/// in `title`, no files.
struct TextMomentDraft: Codable, Equatable {
    var capturedAt: CaptureTime
    var caption = ""
    var body = ""
    var place: ReviewPlace?
    var tags: [String] = []
    var mood: Mood?
    /// A place or "No place" was picked: a late location fix no longer fills it in.
    var placeWasChosen = false
    /// P8.12 DD05: a Journaling Suggestion's writing prompt, shown as a hint and never saved with the moment.
    var prompt: String?
}

enum TextMoment {
    static let captionLimit = 80
    static let bodyLimit = 500
    /// What a tile or a movie's paper card shows; the full body stays on the Memory Card.
    static let excerptLimit = 140
    /// What a small tile has room for.
    static let tileExcerptLimit = 60

    /// Trimmed at both ends and cut to `limit` characters (whole characters, never half an emoji).
    static func cleaned(_ text: String, limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Save needs words in the body.
    static func canSave(_ draft: TextMomentDraft) -> Bool {
        !cleaned(draft.body, limit: bodyLimit).isEmpty
    }

    /// Share text: the caption over the words, nothing else (no place, tags or mood).
    static func shareText(title: String?, body: String?) -> String {
        [title, body].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The start of the body on one line, with "…" when there is more.
    static func excerpt(_ body: String, limit: Int = excerptLimit) -> String {
        let flat = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        guard flat.count > limit else { return flat }
        let cut = flat.prefix(limit)
        // At a word break when there is one in the last part.
        let end = cut.lastIndex(where: \.isWhitespace).flatMap { cut.distance(from: cut.startIndex, to: $0) > limit * 2 / 3 ? $0 : nil } ?? cut.endIndex
        return cut[..<end].trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// What a written moment's paper shows instead of words: a mood alone (P3c §W7) or a voice note alone (P2.3 §X1).
enum PaperFace: Hashable, Sendable {
    case mood(Mood)
    case voice

    var mood: Mood? {
        if case let .mood(mood) = self { mood } else { nil }
    }

    /// Words, mood and voice note as a written moment holds them.
    static func of(mediaType: MediaType, note: String?, mood: Mood?, hasVoice: Bool) -> PaperFace? {
        guard mediaType == .text, (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let mood { return .mood(mood) }
        return hasVoice ? .voice : nil
    }
}

extension Moment {
    /// P3c §W7: a written moment with a mood and no words in the body; it shows its face where the words would be.
    var isMoodOnly: Bool { paperFace?.mood != nil }

    /// P2.3 §X1: a written moment that is only its voice note (no words, no mood).
    var isVoiceOnly: Bool { paperFace == .voice }

    /// A mood or a voice note alone, drawn in place of the words.
    var paperFace: PaperFace? {
        // The voice notes are read only for a written moment without words or a mood.
        guard mediaType == .text else { return nil }
        return PaperFace.of(mediaType: mediaType, note: note, mood: mood, hasVoice: mood == nil && !voiceNotes.isEmpty)
    }

    /// What a written moment's paper says: the start of its words, or the few words of a mood or a voice note alone
    /// (a voice note's transcript when it has none).
    func paperExcerpt(limit: Int = TextMoment.excerptLimit) -> String? {
        guard mediaType == .text else { return nil }
        switch paperFace {
        case .mood: return title
        case .voice: return title ?? voiceNotes.first?.transcript.map { TextMoment.excerpt($0, limit: limit) }
        case nil: return TextMoment.excerpt(note ?? "", limit: limit)
        }
    }

    /// A mood alone: its face on paper of its colour, where the words would be.
    var paperMood: Mood? { paperFace?.mood }
}

extension MomentSaver {
    /// P8.11: saves the written moment; nothing is saved without words in the body, or a mood (P3c, a mood alone).
    func saveText(_ draft: TextMomentDraft) throws -> Moment {
        let body = TextMoment.cleaned(draft.body, limit: TextMoment.bodyLimit)
        guard !body.isEmpty || draft.mood != nil else { throw SaveError.failed }
        let moment = Moment(captured: draft.capturedAt, origin: .manual, mediaType: .text, promptID: nil, createdAt: clock.now())
        let caption = TextMoment.cleaned(draft.caption, limit: TextMoment.captionLimit)
        moment.title = caption.isEmpty ? nil : caption
        moment.note = body.isEmpty ? nil : body
        moment.tags = draft.tags
        moment.mood = draft.mood
        context.insert(moment)
        if let place = draft.place {
            moment.location = MomentLocation(
                latitude: place.latitude, longitude: place.longitude, precision: place.precision, source: place.source, placeLabel: place.label
            )
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw SaveError.failed
        }
        return moment
    }
}
