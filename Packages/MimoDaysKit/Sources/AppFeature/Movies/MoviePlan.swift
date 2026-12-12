@preconcurrency import AVFoundation
import Core
import CoreGraphics
import DesignSystem
import Foundation
import Persistence
import SwiftData

/// A movie as the composer plays it: every clip still in the project and its text cards (U51) in play order, with
/// their files, timing and overlays (11.7). Read from the store on the main actor, then composed anywhere; the editor's
/// stage and the exporter compose the same plan, so the preview is the export.
struct MoviePlan: Sendable, Equatable {
    struct Clip: Sendable, Equatable {
        enum Media: Sendable, Equatable {
            case photo
            /// `start` seconds into the main stream; the selfie stream started `selfieOffset` later than it.
            case video(start: Double, selfieOffset: Double, hasAudio: Bool)
            /// U51: words on paper or plum, or over the first frame of the clip after it. P3c: a mood alone, its face
            /// and name over its few words, on paper of its colour.
            case card(text: String, look: TextCardLook, mood: MoodCard? = nil)
        }

        struct MoodCard: Sendable, Equatable {
            var face: MoodFace.Kind
            var name: String
        }

        /// The moment's id; a text card's own id.
        var momentID: UUID
        var media: Media
        /// Nil for a text card.
        var mainURL: URL?
        var selfieURL: URL?
        /// The selfie window: where it was recorded, or where it was put in the editor (U52), relative to the main
        /// picture; nil without a selfie.
        var window: PiPLayout?
        /// F07's override; nil keeps the recorded spot.
        var placement: MovieSelfiePlacement?
        /// U52: which camera goes where; nil is the window as recorded.
        var layout: ClipCameraLayout?
        var duration: Double
        /// A video's seconds that play before its last frame holds for the rest of `duration` (N11: a trimmed or short
        /// day of "One second per day"); nil plays all of `duration`.
        var shown: Double? = nil
        /// N13 (TR03): the selfie's own seconds, in the main video's; nil: all along.
        var selfieSpan: TimeSpan? = nil
        /// N25: drawn over the clip's cameras, under its captions and pieces.
        var look: VideoLook? = nil
        /// N23 (SM03): the part of the video's seconds that plays slowly, and how many times slower; `duration` counts
        /// it at its played length.
        var slow: TimeSpan? = nil
        var slowFactor: Double = 1
        /// The video's own seconds the clip plays: its time less the slow part's stretch.
        var sourceLength: Double { (shown ?? duration) - (slow.map { $0.duration * (slowFactor - 1) } ?? 0) }
        /// How this clip comes in after the one before.
        var transition: MovieTransition
        /// U53, with `.atmosphere`: how long the sound leads and which.
        var atmosphere: MovieAtmosphere?
        /// "Wed, Oct 7 · Oakland" (F08), nil when neither is shown.
        var caption: String?
        var voiceURL: URL?
        var soundOn: Bool
        /// U52: this clip's own sound, 0...1, on top of the movie's level.
        var volume: Double = 1
        /// N29: this clip's voice comment and the movie's music or voice-over under it, 0...1, on top of the movie's
        /// levels; a change from one clip to the next glides.
        var voiceVolume: Double = 1
        var trackVolume: Double = 1
        /// The main picture's upright size in pixels: where the window goes on the stage (U52).
        var pictureSize: CGSize?
        /// The camera's format: the part of the picture its pieces (TX04) were placed on.
        var format: CaptureFormat?

        var isCard: Bool {
            if case .card = media { true } else { false }
        }

        /// Where in its moment's video the clip starts (a photo's or card's: 0).
        var mediaStart: Double {
            if case let .video(start, _, _) = media { start } else { 0 }
        }

        /// N23: when the video's second `mediaStart + seconds` shows, in seconds into the clip: later past a slow part.
        func played(_ seconds: Double) -> Double {
            guard let slow else { return seconds }
            let from = slow.start - mediaStart, to = slow.end - mediaStart
            if seconds <= from { return seconds }
            if seconds <= to { return from + (seconds - from) * slowFactor }
            return seconds + (to - from) * (slowFactor - 1)
        }

        /// U53: seconds of sound before the picture, never more than half the item.
        var lead: Double? {
            guard transition == .atmosphere else { return nil }
            return min(atmosphere?.lead ?? MovieAtmosphere().lead, duration / 2)
        }
    }

    /// The movie's one track (F09), played at `gain`: the person's own audio file from the start, fading in and out,
    /// or their voice from where the movie was when it was recorded, which doesn't fade (its first and last words
    /// would).
    struct Music: Sendable, Equatable {
        var url: URL
        var gain: Double
        var fades = true
        /// Seconds into the movie where it starts.
        var start: Double = 0
        /// A voice: the moments the movie showed when it was recorded.
        var recordedOver: Set<UUID>?
    }

    /// N20/N26: a word, a sticker, confetti or fireworks over the picture, at its own time in the movie. Also a
    /// moment's own (TX04), kept with it as JSON, its seconds counted from the moment's video start.
    struct Overlay: Sendable, Hashable, Identifiable, Codable {
        var id: UUID
        var kind: OverlayKind
        var text: String
        var sticker: OverlaySticker?
        var font: OverlayFont
        var color: OverlayColor
        var backing: OverlayBacking
        var start: Double
        var duration: Double
        /// The centre as a share of the frame, from the top left.
        var centerX: Double
        var centerY: Double
        var scale: Double
        /// Degrees, clockwise.
        var rotation: Double
        /// Placed on the camera: the moment whose clip it rides with, `start` counted from that moment's video start.
        var momentID: UUID?

        var end: Double { start + duration }

        func isShown(at seconds: Double) -> Bool { seconds >= start && seconds < end }

        /// The same confetti every time this piece plays.
        var seed: UInt64 { withUnsafeBytes(of: id.uuid) { $0.load(as: UInt64.self) } }
    }

    var clips: [Clip]
    var aspectRatio: MovieAspectRatio
    var fit: MovieFit
    /// F08's title over the first clip; nil when it's off.
    var title: String?
    /// F09's levels, 0...1.
    var clipSoundLevel: Double
    var voiceNoteLevel: Double
    /// N29: every music piece and voice-over, in the order they start; all of them play, none replaces another.
    var music: [Music] = []
    /// N20/N26, in the order they start: a later one is drawn over an earlier one. A moment's (`momentID`) count from
    /// its video's start: `placedOverlays` puts them on the movie's time.
    var overlays: [Overlay] = []

    /// Every piece on the movie's time and frame, in the order they start. A moment's own plays where its clip is,
    /// over the part of it the clip shows and on its picture; one whose clip isn't in the movie, or whose seconds were
    /// trimmed away, doesn't play.
    var placedOverlays: [Overlay] {
        let starts = momentStarts
        return overlays.compactMap { place($0, starts) }.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
    }

    /// One piece on the movie's time and frame; nil when it doesn't play.
    func place(_ overlay: Overlay) -> Overlay? { place(overlay, momentStarts) }

    /// Where each moment's clips start in the movie, in the movie's order.
    private var momentStarts: [UUID: [(start: Double, clip: Clip)]] {
        var starts: [UUID: [(start: Double, clip: Clip)]] = [:]
        var cursor = 0.0
        for clip in clips {
            if !clip.isCard { starts[clip.momentID, default: []].append((cursor, clip)) }
            cursor += clip.duration
        }
        return starts
    }

    /// A moment's piece plays in the first of its clips that shows its seconds. A clip that plays fewer seconds than
    /// it lasts (N11) holds its last frame, and a piece on that frame holds with it.
    private func place(_ overlay: Overlay, _ starts: [UUID: [(start: Double, clip: Clip)]]) -> Overlay? {
        guard let momentID = overlay.momentID else { return overlay }
        for (start, clip) in starts[momentID] ?? [] {
            let plays = clip.shown ?? clip.duration
            let from = clip.played(max(overlay.start - clip.mediaStart, 0))
            let end = clip.played(overlay.end - clip.mediaStart)
            let to = end >= plays ? clip.duration : end
            guard from < plays, to - from > 0.05 else { continue }
            var placed = overlay
            placed.start = start + from
            placed.duration = to - from
            placed.momentID = nil
            if !overlay.kind.fillsTheFrame { onPicture(&placed, of: clip) }
            return placed
        }
        return nil
    }

    /// Placed on the camera's frame, which is the clip's picture: on the movie's frame, where and as large as the
    /// picture is drawn (a 16:9 moment in a 9:16 movie sits in its middle band).
    private func onPicture(_ piece: inout Overlay, of clip: Clip) {
        let canvas = aspectRatio.renderSize(.p1080)
        // Shown alone or as halves, a camera's picture isn't the frame the pieces were placed on: the movie's frame.
        let onMain = ![.swapped, .selfieOnly, .sideBySide].contains(clip.layout)
        let source = onMain ? clip.pictureSize ?? canvas : canvas
        let picture = MovieComposer.pictureRect(source: source, canvas: canvas, fit: fit)
        // The camera showed only its format's part of the picture (a square's middle).
        var rect = picture
        if onMain, clip.pictureSize != nil, let format = clip.format {
            let crop = MomentComposition.formatCrop(source, format)
            let share = picture.width / source.width
            rect = CGRect(
                x: picture.minX + crop.minX * share, y: picture.minY + crop.minY * share, width: crop.width * share, height: crop.height * share
            )
        }
        piece.centerX = (rect.minX + piece.centerX * rect.width) / canvas.width
        piece.centerY = (rect.minY + piece.centerY * rect.height) / canvas.height
        piece.scale *= min(rect.width, rect.height) / min(canvas.width, canvas.height)
    }

    var duration: Double { clips.reduce(0) { $0 + $1.duration } }

    /// How long a photo can be made to show (F06's Trim).
    static let shortestPhoto = 1.0
    static let longestPhoto = 6.0

    @MainActor
    init(_ project: MovieProject, store: MediaStore) {
        aspectRatio = project.aspectRatio
        fit = project.fit
        title = project.showsTitle ? project.title : nil
        clipSoundLevel = project.clipSoundLevel
        voiceNoteLevel = project.voiceNoteLevel
        music = Self.ordered(project.audioTracks).compactMap { track in
            (try? store.url(for: track.relativePath)).map {
                Music(
                    url: $0, gain: track.gain, fades: track.kind == .soundtrack, start: max(track.startOffset, 0),
                    recordedOver: track.recordedOver.map(Set.init)
                )
            }
        }
        let clips: [(Int, Clip)] = MovieStore.liveClips(of: project).compactMap { clip in
            guard let moment = clip.moment,
                  let planned = Self.clip(
                      clip, moment, showsDates: project.showsDates, showsPlaces: project.showsPlaces,
                      isOneSecond: project.sourceRule.kind == .oneSecondPerDay, store: store
                  )
            else { return nil }
            return (clip.position, planned)
        }
        overlays = project.overlays.sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }.map(Overlay.init)
        let cards = project.textCards.map { ($0.position, Self.card($0, store: store)) }
        self.clips = (clips + cards).sorted { $0.0 < $1.0 }.map(\.1)
    }

    init(
        clips: [Clip], aspectRatio: MovieAspectRatio, fit: MovieFit, title: String? = nil, clipSoundLevel: Double = 0.7,
        voiceNoteLevel: Double = 1, music: [Music] = []
    ) {
        self.clips = clips
        self.aspectRatio = aspectRatio
        self.fit = fit
        self.title = title
        self.clipSoundLevel = clipSoundLevel
        self.voiceNoteLevel = voiceNoteLevel
        self.music = music
    }

    @MainActor
    private static func clip(
        _ clip: MovieClip, _ moment: Moment, showsDates: Bool, showsPlaces: Bool, isOneSecond: Bool, store: MediaStore
    ) -> Clip? {
        let summary = MomentSummary(moment)
        let caption = captionLine(summary, showsDates: showsDates, showsPlaces: showsPlaces)
        // P8.11: a written moment is a paper card with the start of its words, timed like a photo.
        if moment.mediaType == .text {
            return Clip(
                momentID: moment.id,
                media: .card(
                    text: moment.paperExcerpt() ?? "", look: .paper,
                    mood: moment.paperMood.map { Clip.MoodCard(face: $0.face, name: $0.nameString) }
                ),
                mainURL: nil, selfieURL: nil,
                window: nil, placement: nil, layout: nil,
                duration: min(max(clip.trimEnd ?? MovieSelection.photoSeconds, MoviePlan.shortestPhoto), MoviePlan.longestPhoto),
                transition: clip.transition, atmosphere: clip.atmosphere, caption: caption,
                voiceURL: clip.includesVoiceNote ? moment.voiceNotes.first.flatMap { try? store.url(for: $0.relativePath) } : nil, soundOn: false
            )
        }
        guard var mainPath = summary.mainPath, var mainURL = try? store.url(for: mainPath) else { return nil }
        var selfieURL = summary.selfiePath.flatMap { try? store.url(for: $0) }
        // P8.6: a Live Photo plays its motion, on its own; the still when the motion is gone.
        let motion = moment.mediaType == .photo ? moment.livePhotoMotion.flatMap { media in
            (try? store.url(for: media.relativePath)).flatMap { FileManager.default.fileExists(atPath: $0.path) ? (media, $0) : nil }
        } : nil
        if let motion {
            mainPath = motion.0.relativePath
            mainURL = motion.1
            selfieURL = nil
        }
        // Decoded once: each read of `edits` decodes it anew.
        let edits = moment.edits
        let media: Clip.Media
        var duration: Double
        var shown: Double?
        var slow: (span: TimeSpan, factor: Double)?
        if moment.mediaType == .video || motion != nil {
            let main = moment.media.first { $0.relativePath == mainPath }
            let selfie = motion == nil ? moment.media.first { $0.relativePath == summary.selfiePath } : nil
            let length = main?.duration ?? MovieSelection.longestVideoSeconds
            // N13: inside the moment's own ends, when it has them.
            let kept = motion == nil ? EditTimeline(edits: edits, duration: length).kept : TimeSpan(start: 0, end: length)
            let start = min(max(clip.trimStart ?? kept.start, kept.start), max(kept.end - 0.1, kept.start))
            // A clip's length stays when its start moves up into the kept seconds (a day's 0-1 s, kept from 3 s).
            let wanted = clip.trimEnd.map { $0 - (clip.trimStart ?? 0) } ?? MovieSelection.longestVideoSeconds
            let end = min(start + max(wanted, 0.1), kept.end)
            media = .video(start: start, selfieOffset: selfie?.startOffset ?? 0, hasAudio: main?.hasAudio ?? false)
            // N11: every day of "One second per day" is a second; a shorter video holds its last frame for the rest.
            duration = isOneSecond ? OneSecondPerDay.seconds : max(end - start, 0.1)
            if isOneSecond { shown = min(max(end - start, 0.1), duration) }
            // N23: the slow part plays slowly here too and counts at its played length; a day's second doesn't.
            let timeline = EditTimeline(edits: edits, duration: length)
            if !isOneSecond, motion == nil, let part = timeline.slow {
                let from = max(part.start, start), to = min(part.end, end)
                if to - from >= 0.05 {
                    slow = (TimeSpan(start: from, end: to), timeline.factor)
                    duration += (to - from) * (timeline.factor - 1)
                }
            }
        } else {
            media = .photo
            // A photo's trim is how long it shows (F06's Trim).
            duration = min(max(clip.trimEnd ?? MovieSelection.photoSeconds, MoviePlan.shortestPhoto), MoviePlan.longestPhoto)
        }
        let voice = clip.includesVoiceNote ? moment.voiceNotes.first.flatMap { try? store.url(for: $0.relativePath) } : nil
        var planned = Clip(
            momentID: moment.id, media: media, mainURL: mainURL, selfieURL: selfieURL,
            window: selfieURL == nil ? nil : clip.pipFrame ?? moment.pipLayout, placement: clip.selfiePlacement,
            // H.8: a moment kept in halves stays in halves until the clip picks otherwise.
            layout: selfieURL == nil ? nil : clip.cameraLayout ?? (summary.isHalves ? .sideBySide : nil), duration: duration, shown: shown,
            transition: clip.transition,
            atmosphere: clip.atmosphere, caption: caption,
            voiceURL: voice, soundOn: clip.clipAudio != .muted, volume: clip.clipVolume,
            voiceVolume: clip.voiceNoteVolume, trackVolume: clip.trackVolume,
            pictureSize: moment.media.first { $0.relativePath == mainPath }.map { media in
                // Photos keep their EXIF turn: 5-8 lie on their side.
                (5...8).contains(media.orientation) && moment.mediaType == .photo && motion == nil
                    ? CGSize(width: media.pixelHeight, height: media.pixelWidth) : CGSize(width: media.pixelWidth, height: media.pixelHeight)
            },
            format: moment.captureFormat
        )
        if motion == nil, selfieURL != nil { planned.selfieSpan = edits.selfieSpan }
        if let slow {
            planned.slow = slow.span
            planned.slowFactor = slow.factor
        }
        // N25: the clip's own look, else the movie's, else the moment's own; None on the clip wins.
        let look = clip.videoLook ?? clip.project?.videoLook ?? edits.look
        planned.look = look?.isNone == false ? look : nil
        return planned
    }

    /// The date and place line under a clip, as the movie's options say.
    @MainActor
    private static func captionLine(_ summary: MomentSummary, showsDates: Bool, showsPlaces: Bool) -> String? {
        var parts: [String] = []
        if showsDates, let zone = TimeZone(identifier: summary.captured.timeZoneID) {
            parts.append(summary.captured.instant.formatted(Date.FormatStyle(timeZone: zone).weekday(.abbreviated).month(.abbreviated).day().locale(AppLanguage.shared.locale)))
        }
        if showsPlaces, let place = summary.place { parts.append(place) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// U51: the card for as long as it's set to show, with the voice comment picked for it.
    @MainActor
    private static func card(_ card: MovieTextCard, store: MediaStore) -> Clip {
        // rev-library: only a voice the editor offers, a note of a clip still in the movie whose moment isn't deleted,
        // so a card never plays one the card sheet can't show.
        let offered = card.project.map { MovieStore.liveClips(of: $0).compactMap { $0.moment?.voiceNotes.first } } ?? []
        let voice = card.voiceNoteID.flatMap { id in offered.first { $0.id == id } }.flatMap { try? store.url(for: $0.relativePath) }
        return Clip(
            momentID: card.id, media: .card(text: card.text, look: card.look), mainURL: nil, selfieURL: nil, window: nil,
            placement: nil, layout: nil, duration: card.duration, transition: card.transition, atmosphere: card.atmosphere,
            caption: nil, voiceURL: voice, soundOn: false
        )
    }
}

extension MovieAspectRatio {
    /// The frame in pixels: the short side is the resolution's number (1080p 9:16 is 1080x1920).
    func renderSize(_ resolution: MovieResolution) -> CGSize {
        let short: CGFloat = switch resolution {
        case .p720: 720
        case .p1080: 1080
        case .p2160: 2160
        }
        return switch self {
        case .portrait9x16: CGSize(width: short, height: short * 16 / 9)
        case .landscape16x9: CGSize(width: short * 16 / 9, height: short)
        case .square1x1: CGSize(width: short, height: short)
        }
    }
}

extension MoviePlan {
    /// Doc 01 §16: a moment whose picture can't be read any more (a damaged file) is left out of the export, as a
    /// deleted one is, rather than stopping it or showing an empty frame (Andrew, 2026-11-16).
    func leavingOutUnreadable() async -> MoviePlan {
        leavingOut(await unreadableMoments())
    }

    /// The plan without the clips of `unreadable` moments. A voice recorded over the movie keeps to its pictures: a
    /// clip it was recorded over that broke since takes its time before the voice out from under it. One that was
    /// unreadable already wasn't on the voice's timeline.
    func leavingOut(_ unreadable: Set<UUID>) -> MoviePlan {
        var plan = self
        plan.clips.removeAll { !$0.isCard && unreadable.contains($0.momentID) }
        plan.music = music.map { piece in
            guard let recordedOver = piece.recordedOver else { return piece }
            var piece = piece
            var at = 0.0
            var shift = 0.0
            for clip in clips where at < piece.start {
                let broken = !clip.isCard && unreadable.contains(clip.momentID)
                if broken, !recordedOver.contains(clip.momentID) { continue }
                if broken { shift += min(clip.duration, piece.start - at) }
                at += clip.duration
            }
            piece.start -= shift
            return piece
        }
        return plan
    }

    /// The movie's music pieces and voice-overs as they start, the same order every time.
    @MainActor
    static func ordered(_ tracks: [MovieAudioTrack]) -> [MovieAudioTrack] {
        tracks.sorted { ($0.startOffset, $0.id.uuidString) < ($1.startOffset, $1.id.uuidString) }
    }

    /// The moments whose picture can't be read: the editor leaves them out too, so its preview is the export
    /// (rev-library).
    func unreadableMoments(skipping checked: Set<UUID> = []) async -> Set<UUID> {
        var found: Set<UUID> = []
        for clip in clips where !clip.isCard && !checked.contains(clip.momentID) {
            if await !clip.isReadable { found.insert(clip.momentID) }
        }
        return found
    }
}

private extension MoviePlan.Clip {
    var isReadable: Bool {
        get async {
            guard let mainURL else { return isCard }
            switch media {
            case .card: return true
            case .photo: return ImageDecoding.thumbnailNow(mainURL, maxPixelSize: 64) != nil
            case .video: return (try? await AVURLAsset(url: mainURL).loadTracks(withMediaType: .video).first) != nil
            }
        }
    }
}

extension MoviePlan.Overlay {
    @MainActor
    init(_ overlay: MovieOverlay) {
        self.init(
            id: overlay.id, kind: overlay.kind, text: overlay.text, sticker: overlay.sticker, font: overlay.font, color: overlay.color,
            backing: overlay.backing, start: overlay.start, duration: overlay.duration, centerX: overlay.centerX, centerY: overlay.centerY,
            scale: overlay.scale, rotation: overlay.rotation, momentID: overlay.momentID
        )
    }
}

extension Moment {
    /// TX04: the pieces placed on the camera, their seconds from the video's start (a photo's: from 0, as long as it
    /// shows). Empty: none.
    var pieces: [MoviePlan.Overlay] {
        get { piecesData.flatMap { try? JSONDecoder().decode([MoviePlan.Overlay].self, from: $0) } ?? [] }
        set { piecesData = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue) }
    }
}
