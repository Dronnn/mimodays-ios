@preconcurrency import AVFoundation
import Core
import Foundation
import Observation
import os
import Persistence
import SwiftData
import UIKit

/// M07: what can change about a saved moment - its words, voice note, place and favourite. The picture and its time
/// stay as they were. Nothing is written until Save.
@MainActor
@Observable
final class EditMomentModel: Identifiable, PlaceChoosing {
    /// The voice note as it will be saved: the one already kept, or a new recording waiting in a temporary file.
    enum Voice: Equatable {
        case saved(path: String, duration: Double)
        case recorded(ReviewVoiceNote)

        var duration: Double {
            switch self {
            case let .saved(_, duration): duration
            case let .recorded(voice): voice.duration
            }
        }
    }

    let id: UUID
    let library: MediaLibrary
    /// N27: a vault moment is deleted from its card only (for good, with its own question).
    let isInVault: Bool
    let captured: CaptureTime
    let mediaType: MediaType
    /// What it has as saved, for the delete sheet (M15).
    private(set) var parts: MomentParts
    /// N2: both cameras' files while the moment shows both, out of the vault: the Cameras row.
    private(set) var cameras: KeepingCamera?
    private(set) var thumbnail: UIImage?
    var caption: String
    var note: String
    var isFavorite: Bool
    /// P8.4, P8.10.
    var tags: [String]
    var mood: Mood?
    private(set) var place: ReviewPlace?
    private(set) var placeWasChosen = false
    private(set) var voice: Voice?
    /// The collections it will be in.
    var collectionIDs: Set<UUID>
    private(set) var isSaving = false
    /// The voice note playing from its row, and how far it is, in seconds.
    private(set) var isPlayingVoice = false
    private(set) var voiceTime: Double = 0

    // Choosing a place later: no current city or nearby places, only search (near where it was), recents and No place.
    let currentPlace: ReviewPlace? = nil
    let isLocating = false
    let nearby: [PlaceSuggestion] = []

    private let original: (caption: String, note: String, isFavorite: Bool, place: ReviewPlace?, voice: Voice?)
    private let originalCollections: Set<UUID>
    private let originalTags: [String]
    private let originalMood: Mood?
    private var thumbnailPath: String?
    private let voiceServices: VoiceServices
    private let places: PlaceServices
    private var transcription: Task<Void, Never>?
    /// Made on the first play, not with the screen: every AVPlayer starts its own playback machinery at once, and most
    /// screens never play their voice note (snapshot runs made hundreds and ran out of threads).
    @ObservationIgnored private var madeVoicePlayer: AVPlayer?
    var voicePlayer: AVPlayer {
        if let madeVoicePlayer { return madeVoicePlayer }
        let player = AVPlayer()
        madeVoicePlayer = player
        return player
    }
    @ObservationIgnored private var voiceClock: Any?
    @ObservationIgnored private var voiceEnd: (any NSObjectProtocol)?
    private let logger = Logger(subsystem: "MimoDays", category: "EditMoment")

    /// Nil when the moment is gone.
    init?(id: UUID, library: MediaLibrary, voice: VoiceServices, places: PlaceServices) {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let moment = try? library.context.fetch(descriptor).first, moment.deletedAt == nil else { return nil }
        self.id = id
        self.library = library
        isInVault = moment.isInVault
        voiceServices = voice
        self.places = places
        captured = MomentSummary(moment).captured
        mediaType = moment.mediaType
        parts = MomentParts(moment)
        thumbnailPath = moment.media.first { $0.role == .thumbnail }?.relativePath
        cameras = Self.cameras(moment)
        let place = moment.location.map {
            ReviewPlace(label: $0.placeLabel, latitude: $0.latitude, longitude: $0.longitude, precision: $0.precision, source: $0.source)
        }
        let saved = moment.voiceNotes.first.map { Voice.saved(path: $0.relativePath, duration: $0.duration) }
        original = (moment.title ?? "", moment.note ?? "", moment.isFavorite, place, saved)
        caption = original.caption
        note = original.note
        isFavorite = original.isFavorite
        self.place = place
        self.voice = saved
        originalTags = moment.tags
        originalMood = moment.mood
        tags = originalTags
        mood = originalMood
        originalCollections = Set(moment.memberships.compactMap(\.collection?.id))
        collectionIDs = originalCollections
        originalLook = moment.edits.look.flatMap { $0.isNone ? nil : $0 }
        look = originalLook
    }

    // MARK: Look (N25)

    /// FX02: drawn over the pictures from Save on; the files stay as they are.
    var look: VideoLook?
    private(set) var originalLook: VideoLook?
    /// Photos and videos have a look; written moments don't.
    var hasLook: Bool { mediaType == .photo || mediaType == .video }

    /// The main camera as it is now (Trim may have cut it), at its first kept second, for the Look tiles.
    func lookPicture() async -> UIImage? {
        guard let moment = fetchMoment(), let main = MomentTrimmer.main(of: moment),
              let url = try? library.store.url(for: main.relativePath) else { return nil }
        return await ReviewModel.still(url, maxPixelSize: 600, at: moment.mediaType == .video ? moment.edits.trim?.start ?? 0 : 0)
    }

    var hasChanges: Bool {
        caption != original.caption || note != original.note || isFavorite != original.isFavorite
            || (placeWasChosen && place != original.place) || voice != original.voice || collectionIDs != originalCollections
            || tags != originalTags || mood != originalMood || look != originalLook
    }

    /// P8.11: a written moment keeps words in the body, or its mood (P3c: a mood alone).
    var canSave: Bool {
        mediaType != .text || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || mood != nil
    }

    func loadThumbnail() async {
        guard thumbnail == nil, let path = thumbnailPath, let url = try? library.store.url(for: path),
              let image = try? await library.thumbnails.thumbnail(for: url, maxPixelSize: 400) else { return }
        thumbnail = UIImage(cgImage: image)
    }

    // MARK: Cameras (N2)

    private static func cameras(_ moment: Moment) -> KeepingCamera? {
        guard CameraSplit.canSplit(moment), let both = CameraSplit.cameras(of: moment) else { return nil }
        return KeepingCamera(id: moment.id, mainPath: both.main.relativePath, selfiePath: both.selfie.relativePath)
    }

    /// The two cameras' pictures for the sheet.
    func cameraImages() async -> (main: UIImage?, selfie: UIImage?) {
        func image(_ path: String?) async -> UIImage? {
            guard let path, let url = try? library.store.url(for: path),
                  let image = try? await library.thumbnails.thumbnail(for: url, maxPixelSize: 600) else { return nil }
            return UIImage(cgImage: image)
        }
        return await (image(cameras?.mainPath), image(cameras?.selfiePath))
    }

    /// The other camera goes to Recently deleted at once, like Delete moment; the rest waits for Save.
    func keepOneCamera(deleting camera: CameraSplit.Camera) async {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let moment = try? library.context.fetch(descriptor).first else { return }
        do {
            try await CameraSplit(library: library).delete(camera, of: moment)
        } catch {
            logger.error("Keeping one camera failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        cameras = Self.cameras(moment)
        parts = MomentParts(moment)
        thumbnailPath = moment.media.first { $0.role == .thumbnail }?.relativePath
        thumbnail = nil
        await loadThumbnail()
    }

    // MARK: Trim (N13)

    /// A trim is still being kept: Trim waits for it.
    private(set) var isTrimming = false

    /// What Trim opens with; nil for a photo and in the vault.
    func trimSession() -> TrimSession? {
        guard mediaType == .video, !isTrimming, let moment = fetchMoment() else { return nil }
        return TrimSession(ViewerMoment(moment), store: library.store)
    }

    /// At once, like Keep one camera; the rest waits for Save.
    func trim(with trim: TrimModel, cut: Bool) async {
        guard !isTrimming, let moment = fetchMoment() else { return }
        isTrimming = true
        defer { isTrimming = false }
        await MomentTrimmer(library: library).apply(trim, cut: cut, to: moment)
        // A cut can take the selfie with it.
        cameras = Self.cameras(moment)
        parts = MomentParts(moment)
        thumbnailPath = moment.media.first { $0.role == .thumbnail }?.relativePath
        thumbnail = nil
        await loadThumbnail()
    }

    private func fetchMoment() -> Moment? {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? library.context.fetch(descriptor).first
    }

    // MARK: Place

    func choose(_ place: ReviewPlace?) {
        self.place = place
        placeWasChosen = true
    }

    func loadNearby() async {}

    func searchPlaces(_ text: String) async -> [PlaceSuggestion] {
        let near = original.place.flatMap { place in
            place.latitude.flatMap { latitude in
                place.longitude.map { GeoPoint(latitude: latitude, longitude: $0, horizontalAccuracy: 1000) }
            }
        }
        return await places.lookup.search(text, near: near)
    }

    func recentPlaces() -> [RecentPlace] {
        places.recents()
    }

    // MARK: Voice note

    func makeVoiceRecording() throws -> VoiceRecording {
        let url = try CaptureFiles.temporaryURL("m4a")
        Task { [transcriber = voiceServices.transcriber] in await transcriber.prepare() }
        return VoiceRecording(recorder: voiceServices.makeRecorder(), url: url, limit: ReviewModel.voiceLimit)
    }

    /// A new recording replaces the voice note when saved. Under half a second is dropped.
    func addVoice(at url: URL, recordedAt: Date) {
        guard let read = VoiceWaveform.read(url, bars: ReviewModel.voiceBars), read.duration >= 0.5 else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        discardRecording()
        stopVoice()
        voice = .recorded(ReviewVoiceNote(url: url, duration: read.duration, recordedAt: recordedAt))
        transcription = Task { [weak self, transcriber = voiceServices.transcriber] in
            let text = await transcriber.transcribe(url)
            guard let self, !Task.isCancelled, case .recorded(var voice) = self.voice, voice.url == url, let text else { return }
            voice.transcript = text
            self.voice = .recorded(voice)
        }
    }

    func removeVoice() {
        stopVoice()
        discardRecording()
        voice = nil
    }

    /// Plays the voice note as it will be saved, or stops it.
    func toggleVoice() {
        if isPlayingVoice {
            stopVoice()
            return
        }
        let url: URL? = switch voice {
        case let .saved(path, _): try? library.store.url(for: path)
        case let .recorded(recorded): recorded.url
        case nil: nil
        }
        guard let url else { return }
        let item = AVPlayerItem(url: url)
        voicePlayer.replaceCurrentItem(with: item)
        voiceEnd = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopVoice() }
        }
        voiceClock = voicePlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.voiceTime = time.seconds }
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        isPlayingVoice = true
        voicePlayer.play()
    }

    func stopVoice() {
        madeVoicePlayer?.pause()
        madeVoicePlayer?.replaceCurrentItem(with: nil)
        if let voiceClock { madeVoicePlayer?.removeTimeObserver(voiceClock) }
        voiceClock = nil
        if let voiceEnd { NotificationCenter.default.removeObserver(voiceEnd) }
        voiceEnd = nil
        voiceTime = 0
        isPlayingVoice = false
    }

    /// A recording that won't be kept: its temporary file goes.
    /// Movie drafts that use it (M15's note).
    var movieDrafts: Int { (try? deletionStore.movieDrafts(using: [id])) ?? 0 }

    /// Drops what was recorded here and moves the moment to Recently deleted; false when that failed.
    /// One that failed (no space) leaves the editor as it was, Save working.
    func delete() -> Bool {
        do {
            try deletionStore.moveToRecentlyDeleted([id])
            // A Save still waiting for its transcript writes nothing into the deleted moment (Recover would show it).
            isDiscarded = true
            discardRecording()
            return true
        } catch {
            logger.error("Deleting the moment failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private var deletionStore: DeletionStore { DeletionStore(context: library.context, store: library.store) }

    /// Discard changes: drops the recording, and a Save still waiting for its transcript writes nothing.
    func discard() {
        isDiscarded = true
        discardRecording()
    }

    private var isDiscarded = false

    func discardRecording() {
        transcription?.cancel()
        transcription = nil
        if case let .recorded(recorded) = voice {
            try? FileManager.default.removeItem(at: recorded.url)
            voice = original.voice
        }
    }

    // MARK: Save

    /// Writes what changed. A failure leaves the stored moment as it was. Throws `CancellationError` when another
    /// save is already running or the changes were discarded while this one waited: nothing was written by it.
    func save() async throws {
        guard !isSaving, !isDiscarded else { throw CancellationError() }
        guard canSave else { throw SaveError.failed }
        isSaving = true
        defer { isSaving = false }
        await transcription?.value
        guard !isDiscarded else { throw CancellationError() }
        let id = id
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let moment = try library.context.fetch(descriptor).first else { return }
        var written: [String] = []
        var replaced: [String] = []
        // All or nothing: a voice note that can't be copied (no space) or a collection that can't be placed leaves the
        // moment as it was, not with its old voice note marked for deletion by the next save.
        do {
            let caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
            moment.title = caption.isEmpty ? nil : caption
            let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
            moment.note = note.isEmpty ? nil : note
            moment.isFavorite = isFavorite
            moment.tags = tags
            moment.mood = mood
            if look != originalLook {
                var edits = moment.edits
                edits.look = look
                moment.edits = edits
            }
            if placeWasChosen, place != original.place {
                if let location = moment.location { library.context.delete(location) }
                moment.location = place.map {
                    MomentLocation(latitude: $0.latitude, longitude: $0.longitude, precision: $0.precision, source: $0.source, placeLabel: $0.label)
                }
            }
            if voice != original.voice {
                replaced = moment.voiceNotes.map(\.relativePath)
                for old in moment.voiceNotes { library.context.delete(old) }
                moment.voiceNotes = []
                if case let .recorded(recorded) = voice {
                    let file = try library.store.store(copyOf: recorded.url, in: .originals)
                    written.append(file.relativePath)
                    let transcript = recorded.transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
                    moment.voiceNotes = [MomentVoiceNote(
                        relativePath: file.relativePath, duration: recorded.duration, recordedAt: recorded.recordedAt,
                        transcript: transcript?.isEmpty == false ? transcript : nil
                    )]
                }
            }
            if collectionIDs != originalCollections {
                try CollectionStore(context: library.context).place(id, in: collectionIDs)
            }
            moment.modifiedAt = Date()
            try library.context.save()
        } catch {
            library.context.rollback()
            for path in written { try? library.store.remove(path) }
            logger.error("Saving the edit failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        for path in replaced {
            try? library.store.remove(path)
            try? library.store.remove(LoopPreviews.path(for: path))
        }
        // N25: grids and sharing show the new look.
        if look != originalLook {
            originalLook = look
            await MomentPictures(library: library).refresh(ViewerMoment(moment))
        }
        if case let .recorded(recorded) = voice {
            try? FileManager.default.removeItem(at: recorded.url)
            // Recorded before iOS had the speech model: its words come into the saved note later (rev-capture 18).
            if recorded.transcript == nil {
                let context = library.context, store = library.store, transcriber = voiceServices.transcriber
                Task { await SavedTranscripts.fill(id, context: context, store: store, transcriber: transcriber) }
            }
        }
    }
}
