@preconcurrency import AVFoundation
import Core
import Foundation
import Observation
import os
import Persistence
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// What screens need to read moments and their media; set once at the root.
struct MediaLibrary {
    let context: ModelContext
    let store: MediaStore
    let thumbnails: ThumbnailPipeline
    /// P3.5: who reads moments' files now; nil where nothing makes videos smaller.
    var use: MediaUse? = nil
    /// P3.6: what was moved to the person's folder.
    var archive: OriginalArchive? = nil
    /// A context doesn't keep its container: work still going in the background (a moment's pictures made again) would
    /// read a closed store.
    private let container: ModelContainer

    init(context: ModelContext, store: MediaStore, thumbnails: ThumbnailPipeline, use: MediaUse? = nil, archive: OriginalArchive? = nil) {
        self.context = context
        self.store = store
        self.thumbnails = thumbnails
        self.use = use
        self.archive = archive
        container = context.container
    }
}

extension EnvironmentValues {
    /// Nil only in previews that never open a moment.
    @Entry var mediaLibrary: MediaLibrary?
}

/// The viewer is opened on one moment among others it can swipe to, in the order they were shown.
struct MomentPager: Hashable {
    /// Where the card was opened from (U42): its back label, and the Map's "2 of 5 at Kentron".
    enum Origin: Hashable {
        /// The calendar, a day, the timeline: the moment's day.
        case day
        case today
        case mosaic
        /// N27 PL11.
        case vault
        case onThisDay
        case favorites
        case search
        /// A collection, by its title.
        case collection(String)
        /// A place on the Map, by its name when it has one.
        case place(String?)
    }

    var ids: [UUID]
    var start: UUID
    var origin = Origin.day
}

/// One moment as the viewer shows it (M05, M06).
struct ViewerMoment: Equatable, Identifiable {
    struct Voice: Equatable {
        var path: String
        var duration: Double
        var transcript: String?
    }

    struct VideoSource: Equatable {
        var mainPath: String
        var selfiePath: String?
        var timing: VideoTiming
        /// The main stream's upright size in pixels.
        var pixelSize: CGSize
        /// Where the selfie window is, as saved on the moment; nil without a selfie stream.
        var layout: PiPLayout?

        var aspectRatio: CGFloat { pixelSize.height > 0 ? pixelSize.width / pixelSize.height : 9.0 / 16.0 }
    }

    /// A photo's upright size and its selfie window as saved (9.28).
    struct PhotoSource: Equatable {
        var pixelSize: CGSize
        /// Nil without a selfie.
        var layout: PiPLayout?
        /// TX04: drawn into the composed picture.
        var pieces: [MoviePlan.Overlay] = []

        var aspectRatio: CGFloat { pixelSize.height > 0 ? pixelSize.width / pixelSize.height : 3.0 / 4.0 }
    }

    /// P8.8: how many times this moment, or the one it repeats, was taken again; 0 when never.
    var thenNowRepeats = 0
    /// P8.6: an imported Live Photo's motion.
    var motionPath: String?
    var id: UUID
    var captured: CaptureTime
    /// The day it's kept under, as Settings › Memories › Days labels it: its day page and hidden day are this one.
    var localDay: Int
    var origin: MomentOrigin
    var mediaType: MediaType
    /// The shape it was recorded in: the Memory Card takes it (U20).
    var format: CaptureFormat
    var place: String?
    var title: String?
    var note: String?
    var isFavorite: Bool
    /// P8.4, P8.10: shown on the card's back.
    var tags: [String] = []
    var mood: Mood?
    /// P8.3: hidden from memories on its own, and hidden because its whole day is.
    var isHidden: Bool
    var isHiddenWithDay = false
    /// N27: in the vault.
    var isInVault = false
    /// N27: locked on its own, and locked because its whole day is (or, N31, a collection it's in).
    var isLocked = false
    var isLockedWithDay = false
    var mainPath: String?
    var selfiePath: String?
    /// The decoded pictures the card shows.
    var picturePaths: [String] { [mainPath, selfiePath].compactMap(\.self) }
    /// The single picture made for sharing (photos).
    var composedPath: String?
    var voice: Voice?
    var video: VideoSource?
    var photo: PhotoSource?
    /// N25 (FX02): drawn over the pictures; nil: as taken.
    var look: VideoLook?
    /// The collections it's in, by name (M05 chips).
    var collections: [CollectionLink]

    /// P3c: a mood alone (written, no words): the card shows its face. P2.3: a voice note alone: its player.
    var paperFace: PaperFace? {
        PaperFace.of(mediaType: mediaType, note: note, mood: mood, hasVoice: voice != nil)
    }

    /// What deleting it names (M15).
    var parts: MomentParts {
        MomentParts(mediaType: mediaType, hasSelfie: selfiePath != nil, hasNote: note != nil, hasVoiceNote: voice != nil)
    }

    struct CollectionLink: Equatable, Identifiable {
        var id: UUID
        var title: String
    }

    init(_ moment: Moment) {
        let summary = MomentSummary(moment)
        id = moment.id
        captured = summary.captured
        localDay = moment.localDay
        tags = moment.tags
        mood = moment.mood
        origin = moment.origin
        mediaType = moment.mediaType
        format = moment.captureFormat
        place = summary.place
        title = moment.title
        note = moment.note.flatMap { $0.isEmpty ? nil : $0 }
        isFavorite = moment.isFavorite
        isHidden = moment.isHiddenFromMemories
        isLocked = moment.isLocked
        isInVault = moment.isInVault
        mainPath = summary.mainPath
        selfiePath = summary.selfiePath
        composedPath = moment.media.first { $0.role == .composedPreview }?.relativePath
        // Decoded once: each read of `edits` decodes it anew.
        let edits = moment.edits
        look = edits.look.flatMap { $0.isNone ? nil : $0 }
        motionPath = moment.mediaType == .photo ? moment.livePhotoMotion?.relativePath : nil
        collections = moment.memberships.compactMap { $0.collection.map { CollectionLink(id: $0.id, title: $0.title) } }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        voice = moment.voiceNotes.first.map { Voice(path: $0.relativePath, duration: $0.duration, transcript: $0.transcript) }
        if moment.mediaType == .photo, let main = moment.media.first(where: { $0.relativePath == summary.mainPath }) {
            // Stored as encoded; EXIF orientations 5-8 turn it a quarter.
            let encoded = CGSize(width: main.pixelWidth, height: main.pixelHeight)
            photo = PhotoSource(
                pixelSize: main.orientation >= 5 ? CGSize(width: encoded.height, height: encoded.width) : encoded,
                layout: summary.selfiePath == nil ? nil : moment.pipLayout,
                pieces: moment.pieces
            )
        }
        if moment.mediaType == .video, let main = moment.media.first(where: { $0.relativePath == summary.mainPath }) {
            let selfie = moment.media.first { $0.relativePath == summary.selfiePath }
            let pixelSize = CGSize(width: main.pixelWidth, height: main.pixelHeight)
            let layout = selfie == nil ? nil : moment.pipLayout
            video = VideoSource(
                mainPath: main.relativePath, selfiePath: selfie?.relativePath,
                timing: VideoTiming(
                    duration: main.duration ?? 0, selfieOffset: selfie?.startOffset ?? 0, hasAudio: main.hasAudio,
                    mainPosition: main.role == .frontSource ? .front : .back,
                    window: layout?.windowFrame(in: MomentComposition.formatCrop(pixelSize, moment.captureFormat).size),
                    halves: layout?.isHalves == true ? moment.captureFormat : nil, format: moment.captureFormat,
                    pieces: moment.pieces, edits: edits.isEmpty ? nil : edits
                ),
                pixelSize: pixelSize, layout: layout
            )
        }
    }
}

/// M05/M06: one moment at a time, swiping to the others it was opened among. Reads the store again when it saves.
@MainActor
@Observable
final class MomentViewerModel {
    /// Shrinks as moments are deleted from here.
    private(set) var ids: [UUID]
    /// The moment on screen.
    var current: UUID?
    private(set) var moments: [UUID: ViewerMoment] = [:]
    /// N27 R12: Then & Now counts only what shows; set by the viewer from the session.
    var locksOpen = false {
        didSet {
            guard locksOpen != oldValue else { return }
            for id in moments.keys {
                guard let moment = try? library.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })).first else { continue }
                moments[id]?.thenNowRepeats = ThenNow.comparison(for: moment, in: library.context, locksOpen: locksOpen, locks: visibility?.locks)?.repeats.count ?? 0
            }
        }
    }
    private(set) var images: [String: UIImage] = [:]
    private(set) var voiceLevels: [UUID: [Float]] = [:]
    /// The moment whose voice note is playing.
    private(set) var playingVoice: UUID?
    /// How far the playing voice note is, in seconds.
    private(set) var voiceTime: Double = 0
    private var voiceClock: Any?
    /// Made on the first play, not with the screen: every AVPlayer starts its own playback machinery at once, and most
    /// screens never play their voice note (snapshot runs made hundreds and ran out of threads).
    @ObservationIgnored private var madeVoicePlayer: AVPlayer?
    var voicePlayer: AVPlayer {
        if let madeVoicePlayer { return madeVoicePlayer }
        let player = AVPlayer()
        madeVoicePlayer = player
        return player
    }

    static let photoPixels = 1600
    static let voiceBars = 22

    let library: MediaLibrary
    let origin: MomentPager.Origin
    private var voiceEnd: (any NSObjectProtocol)?
    private let logger = Logger(subsystem: "MimoDays", category: "Viewer")

    init(pager: MomentPager, library: MediaLibrary) {
        ids = pager.ids
        current = pager.start
        origin = pager.origin
        self.library = library
    }

    var currentMoment: ViewerMoment? { current.flatMap { moments[$0] } }

    func url(_ path: String?) -> URL? {
        path.flatMap { try? library.store.url(for: $0) }
    }

    func image(_ path: String?) -> UIImage? {
        path.flatMap { images[$0] }
    }

    /// The moment, its pictures and its voice note's waveform. Gone moments stay out.
    func load(_ id: UUID) async {
        // One moved into the vault meanwhile (its collection, from another viewer) shows only in the vault.
        guard let moment = fetch(id), moment.deletedAt == nil, !moment.isInVault || origin == .vault else {
            moments[id] = nil
            // Deleted meanwhile: its page goes too, not left empty.
            if fetch(id)?.deletedAt != nil || fetch(id) == nil { removeFromPager(id) }
            return
        }
        var viewed = ViewerMoment(moment)
        let visibility = visibility ?? MemoryVisibility(context: library.context)
        self.visibility = visibility
        viewed.isHiddenWithDay = visibility.isDayHidden(moment.localDay)
        // A locked collection it's in covers it the same way (N31).
        let locks = visibility.locks
        viewed.isLockedWithDay = locks.isDayLocked(moment.localDay) || locks.isLockedWithItsCollection(moment)
        // Shown only on a card that's open; Then & Now leaves out what's locked while the locks are closed.
        viewed.thenNowRepeats = ThenNow.comparison(for: moment, in: library.context, locksOpen: locksOpen, locks: locks)?.repeats.count ?? 0
        moments[id] = viewed
        // rev-library: decoded pictures stay for the pages around the one on screen only; a page further away
        // reads them again when it comes back into view.
        let near = nearbyIDs
        images = images.filter { path, _ in near.contains { moments[$0]?.picturePaths.contains(path) == true } }
        guard near.contains(id) else { return await loadVoiceLevels(id, viewed) }
        // The selfie as big as the main picture: swapped, it fills the card (U23).
        for (path, size) in [(viewed.mainPath, Self.photoPixels), (viewed.selfiePath, Self.photoPixels)] {
            // N25: read again when the look changed.
            guard let path, images[path] == nil || imageLooks[path] != viewed.look, let url = url(path),
                  let image = try? await library.thumbnails.thumbnail(for: url, maxPixelSize: size) else { continue }
            let look = viewed.look
            let looked = look == nil ? image : await Task.detached(priority: .userInitiated) { LookFilter.image(image, look: look) }.value
            // A newer look may have been read while this one was drawn: it stays.
            guard moments[id]?.look == look else { continue }
            images[path] = UIImage(cgImage: looked)
            imageLooks[path] = look
        }
        await loadVoiceLevels(id, viewed)
    }

    /// One recording at a time, each read whole: not on the main thread nor on Swift's own threads.
    private static let waveforms = DispatchQueue(label: "MimoDays.waveforms", qos: .userInitiated)
    @ObservationIgnored private var readingVoices: Set<UUID> = []

    private func loadVoiceLevels(_ id: UUID, _ viewed: ViewerMoment) async {
        guard let voice = viewed.voice, voiceLevels[id] == nil, let url = url(voice.path), readingVoices.insert(id).inserted else { return }
        defer { readingVoices.remove(id) }
        let bars = Self.voiceBars
        voiceLevels[id] = await withCheckedContinuation { continuation in
            Self.waveforms.async { continuation.resume(returning: VoiceWaveform.read(url, bars: bars)?.levels ?? []) }
        }
    }

    /// The page on screen and two either side: the lazy pager lays out the next ones before they show.
    private var nearbyIDs: Set<UUID> {
        guard let current, let index = ids.firstIndex(of: current) else { return Set(current.map { [$0] } ?? []) }
        return Set(ids[max(index - 2, 0)...min(index + 2, ids.count - 1)])
    }

    /// N13 (§X8): what Trim opens with for a video moment; nil for anything else and in the vault.
    func trimSession(_ id: UUID) -> TrimSession? {
        guard !trimming.contains(id) else { return nil }
        return moments[id].flatMap { TrimSession($0, store: library.store) }
    }

    /// N25: the look each decoded picture was drawn in.
    private var imageLooks: [String: VideoLook] = [:]

    /// Moments whose trim is still being kept: Trim waits for it, so a second one counts from the new seconds.
    private(set) var trimming: Set<UUID> = []

    /// The trim from Trim's Done: remembered, or cut into the files.
    func trim(_ id: UUID, with trim: TrimModel, cut: Bool) async {
        guard let moment = fetch(id), !trimming.contains(id) else { return }
        trimming.insert(id)
        defer { trimming.remove(id) }
        await MomentTrimmer(library: library).apply(trim, cut: cut, to: moment)
        await load(id)
    }

    /// Moments deleted elsewhere meanwhile (another viewer opened from this one) leave the pager too.
    func reload() async {
        visibility = nil
        for id in moments.keys { await load(id) }
        // Only when the number of moments changed, and then in one read: the pager can hold the whole library, and
        // every save comes here (P15.7).
        var kept = FetchDescriptor<Moment>(predicate: #Predicate { $0.deletedAt == nil })
        let count = try? library.context.fetchCount(kept)
        guard count == nil || count != keptCount else { return }
        kept.propertiesToFetch = [\.id]
        guard let found = try? library.context.fetch(kept) else { return }
        keptCount = count
        let existing = Set(found.map(\.id))
        for id in ids where !existing.contains(id) { removeFromPager(id) }
    }

    /// Moments not deleted at the last `reload`.
    @ObservationIgnored private var keptCount: Int?
    /// The hidden and locked days and collections, read once for all the pages until something is saved.
    @ObservationIgnored private var visibility: MemoryVisibility?

    func toggleFavorite(_ id: UUID) {
        guard let moment = fetch(id) else { return }
        moment.isFavorite.toggle()
        moment.modifiedAt = Date()
        do {
            try library.context.save()
            moments[id]?.isFavorite = moment.isFavorite
        } catch {
            // Not kept: nothing left for the next save to commit.
            library.context.rollback()
            logger.error("Saving the favourite failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// P8.3: a hide or show that couldn't be saved, for "Try again".
    private(set) var failedVisibility: (id: UUID, hidden: Bool)?

    /// Hide from memories, or Show in memories: at once, no question (BB01).
    func setHidden(_ hidden: Bool, _ id: UUID) {
        guard let moment = fetch(id) else { return }
        failedVisibility = nil
        do {
            try MemoryVisibility.setHidden(hidden, moment, in: library.context)
            moments[id]?.isHidden = hidden
        } catch {
            library.context.rollback()
            failedVisibility = (id, hidden)
            logger.error("Hiding the moment failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// N27 PL06: Move to the vault, or out of it. True when it was saved.
    func moveToVault(_ intoVault: Bool, _ id: UUID) -> Bool {
        do {
            try MomentVault.move([id], intoVault: intoVault, in: library.context)
            moments[id]?.isInVault = intoVault
            return true
        } catch {
            logger.error("Moving to the vault failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// N27 PL06: Lock this moment, or Unlock this moment.
    func setLocked(_ locked: Bool, _ id: UUID) {
        guard let moment = fetch(id) else { return }
        do {
            try MomentLocks.setLocked(locked, moment, in: library.context)
            moments[id]?.isLocked = locked
        } catch {
            logger.error("Locking the moment failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// After the alert's own dismissal, which clears the failure: a second one brings a fresh alert.
    func retryVisibility() {
        guard let failed = failedVisibility else { return }
        Task { self.setHidden(failed.hidden, failed.id) }
    }

    func dismissVisibilityFailure() {
        failedVisibility = nil
    }

    /// Movie drafts that use the moment (M15's note).
    func movieDrafts(_ id: UUID) -> Int {
        (try? deletionStore.movieDrafts(using: [id])) ?? 0
    }

    /// Moves the moment to Recently deleted and shows the next one, or the one before when it was last.
    func delete(_ id: UUID) {
        stopVoice()
        do {
            // N27: a vault moment is gone for good; Recently deleted would show it outside the vault.
            if moments[id]?.isInVault == true {
                try MomentVault.deleteForever([id], in: library.context, store: library.store)
            } else {
                try deletionStore.moveToRecentlyDeleted([id])
            }
        } catch {
            logger.error("Deleting the moment failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        removeFromPager(id)
    }

    /// N2: the other camera goes to Recently deleted; the card shows the one kept.
    func keepOneCamera(deleting camera: CameraSplit.Camera, of id: UUID) async {
        guard let moment = fetch(id) else { return }
        stopVoice()
        // A window just moved is composed first: its pictures must not land over the one camera's.
        await thumbnailRefresh?.value
        do {
            try await CameraSplit(library: library).delete(camera, of: moment)
        } catch {
            logger.error("Keeping one camera failed: \(error.localizedDescription, privacy: .public)")
        }
        await load(id)
    }

    /// To the next (+1) or previous (-1) moment it was opened among, when there is one.
    func step(_ offset: Int) {
        guard let current, let index = ids.firstIndex(of: current), ids.indices.contains(index + offset) else { return }
        withAnimation { self.current = ids[index + offset] }
    }

    /// After Edit moment deleted it.
    func removeFromPager(_ id: UUID) {
        guard let index = ids.firstIndex(of: id) else { return }
        ids.remove(at: index)
        moments[id] = nil
        if current == id { current = ids.isEmpty ? nil : ids[min(index, ids.count - 1)] }
    }

    private var deletionStore: DeletionStore { DeletionStore(context: library.context, store: library.store) }

    /// Plays the voice note, or stops it when it's the one playing.
    func toggleVoice(_ id: UUID) {
        if playingVoice == id {
            stopVoice()
            return
        }
        stopVoice()
        guard let url = url(moments[id]?.voice?.path) else { return }
        let item = AVPlayerItem(url: url)
        voicePlayer.replaceCurrentItem(with: item)
        voiceEnd = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopVoice() }
        }
        voiceClock = voicePlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.voiceTime = time.seconds }
        }
        playingVoice = id
        Task {
            await SoundSession.play(.spokenAudio)
            if playingVoice == id { voicePlayer.play() }
        }
    }

    func stopVoice() {
        madeVoicePlayer?.pause()
        madeVoicePlayer?.replaceCurrentItem(with: nil)
        if let voiceClock { madeVoicePlayer?.removeTimeObserver(voiceClock) }
        voiceClock = nil
        voiceTime = 0
        if let voiceEnd { NotificationCenter.default.removeObserver(voiceEnd) }
        voiceEnd = nil
        playingVoice = nil
    }

    /// Puts the moment in exactly these collections (the ••• menu's Add to collection).
    func setCollections(_ collections: Set<UUID>, for id: UUID) {
        do {
            try CollectionStore(context: library.context).place(id, in: collections)
            try library.context.save()
        } catch {
            library.context.rollback()
            logger.error("Saving collections failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The video as seen (both streams in one file) in a temporary file, for the share sheet.
    func exportVideo(_ id: UUID) async -> URL? {
        guard let composed = await composedVideo(id),
              let session = AVAssetExportSession(asset: composed.asset, presetName: AVAssetExportPresetHighestQuality) else { return nil }
        session.videoComposition = composed.videoComposition
        let url = FileManager.default.temporaryDirectory.appending(path: "MimoDays-\(id.uuidString.prefix(8)).mp4")
        try? FileManager.default.removeItem(at: url)
        do {
            try await session.export(to: url, as: .mp4)
            return url
        } catch {
            logger.error("Exporting the video failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The player's two streams, kept apart: the main one with its sound, and the selfie one on the main
    /// one's timeline (its start offset applied, silent) for the live window over it.
    func playerItems(_ id: UUID) async -> (main: AVPlayerItem, selfie: AVPlayerItem?)? {
        guard let source = moments[id]?.video, let mainURL = url(source.mainPath) else { return nil }
        let edits = source.timing.edits
        let mainAsset = AVURLAsset(url: mainURL)
        var selfie: AVPlayerItem?
        if source.layout != nil, let selfieURL = url(source.selfiePath) {
            do {
                let duration = try await mainAsset.load(.duration)
                let stream = try await VideoComposer.selfieStream(selfieURL, offset: source.timing.selfieOffset, mainDuration: duration, edits: edits)
                let item = AVPlayerItem(asset: stream)
                item.videoComposition = await VideoComposer.lookComposition(for: stream, edits: edits, duration: duration.seconds)
                selfie = item
            } catch {
                logger.error("Reading the selfie stream failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        // N13/N23/N25: the kept seconds, the slow part stretched, the look.
        let played = (try? await VideoComposer.mainStream(mainURL, edits: edits)) ?? mainAsset
        let main = AVPlayerItem(asset: played)
        main.videoComposition = await VideoComposer.lookComposition(for: played, edits: edits, duration: source.timing.duration)
        return (main, selfie)
    }

    /// The player's window moved or changed size: kept on the moment, and used from now on for sharing.
    func setWindow(_ layout: PiPLayout, for id: UUID) {
        guard let moment = fetch(id), let viewed = moments[id],
              let current = viewed.video?.layout ?? viewed.photo?.layout, current != layout else { return }
        var saved = layout
        saved.source = moment.pipLayout?.source ?? layout.source
        moment.pipLayout = saved
        moment.modifiedAt = Date()
        do {
            try library.context.save()
        } catch {
            library.context.rollback()
            logger.error("Saving the selfie window failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        if var video = viewed.video {
            video.layout = saved
            video.timing.window = saved.windowFrame(in: MomentComposition.formatCrop(video.pixelSize, viewed.format).size)
            video.timing.halves = saved.isHalves ? viewed.format : nil
            moments[id]?.video = video
        } else {
            moments[id]?.photo?.layout = saved
        }
        guard let changed = moments[id] else { return }
        let previous = thumbnailRefresh
        thumbnailRefresh = Task {
            await previous?.value
            await recompose(changed)
        }
    }

    /// H.8: the card's switch between the window and halves; kept on the moment like a moved window.
    func setArrangement(_ arrangement: PiPLayout.Arrangement, for id: UUID) {
        guard var layout = moments[id]?.video?.layout ?? moments[id]?.photo?.layout else { return }
        layout.arrangement = arrangement == .halves ? .halves : nil
        setWindow(layout, for: id)
    }

    /// The last rebuild of what grids and sharing show; each waits for the one before, so files are replaced
    /// in order.
    private(set) var thumbnailRefresh: Task<Void, Never>?

    /// Grids and sharing show the window where the viewer put it (`MomentPictures`).
    private func recompose(_ viewed: ViewerMoment) async {
        if let composed = await MomentPictures(library: library).refresh(viewed) {
            moments[viewed.id]?.composedPath = composed
        }
    }

    /// Main and selfie streams as one, the window where the player has it: what sharing exports.
    func composedVideo(_ id: UUID) async -> VideoComposer.Composed? {
        guard let source = moments[id]?.video, let main = url(source.mainPath) else { return nil }
        do {
            return try await VideoComposer.compose(mainURL: main, selfieURL: url(source.selfiePath), timing: source.timing)
        } catch {
            logger.error("Composing the video failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func fetch(_ id: UUID) -> Moment? {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? library.context.fetch(descriptor).first
    }
}

/// N13: a Trim sheet's moment and what it opens with.
struct TrimSession: Identifiable {
    let id: UUID
    let model: TrimModel
    let video: MomentTrimView.Video

    init(id: UUID, model: TrimModel, video: MomentTrimView.Video) {
        self.id = id
        self.model = model
        self.video = video
    }

    /// A saved video moment as filmed; nil for a photo and in the vault.
    @MainActor
    init?(_ viewed: ViewerMoment, store: MediaStore) {
        guard !viewed.isInVault, let video = viewed.video, let mainURL = try? store.url(for: video.mainPath) else { return nil }
        var asFilmed = video.timing
        asFilmed.edits = viewed.look.map { MomentEdits(look: $0) }
        let selfieURL = video.layout == nil ? nil : video.selfiePath.flatMap { try? store.url(for: $0) }
        self.init(
            id: viewed.id,
            model: TrimModel(duration: video.timing.duration, hasSelfie: selfieURL != nil, edits: video.timing.edits),
            video: MomentTrimView.Video(mainURL: mainURL, selfieURL: selfieURL, timing: asFilmed, pixelSize: video.pixelSize)
        )
    }
}
