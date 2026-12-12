@preconcurrency import AVFoundation
import Core
import Foundation
import ImageIO
import Observation
import Persistence
import UIKit

/// Review (C07), or C13d after a recording that stopped early: the capture before it is kept.
@MainActor
@Observable
final class ReviewModel {
    /// One line (Andrew, 2026-11-13: a short caption; the longer note is C08).
    static let captionLimit = 80
    /// C08 counter: "86 / 500".
    static let noteLimit = 500
    /// C09: "0:12 / 1:00".
    static let voiceLimit: TimeInterval = 60
    /// C10 waveform bars.
    static let voiceBars = 38

    let capture: CaptureResult
    /// The surprise this capture answers, if it was opened in time.
    let promptID: UUID?
    /// The saved moment's id, from the start (rev-capture 19).
    let momentID: UUID
    /// P8.8: the moment this captures again.
    let repeatOf: UUID?
    /// P8.4, P8.10.
    var tags: [String] = [] {
        didSet { keepDraft() }
    }
    var mood: Mood? {
        didSet { keepDraft() }
    }
    /// The review's own placement: moving the window here doesn't change the camera's default.
    var window: CameraSettings.SelfieWindow {
        didSet { keepDraft() }
    }

    var caption = "" {
        didSet {
            if caption.count > Self.captionLimit { caption = String(caption.prefix(Self.captionLimit)) }
            keepDraft()
        }
    }

    /// C08's text; empty means no note.
    var note = "" {
        didSet {
            if note.count > Self.noteLimit { note = String(note.prefix(Self.noteLimit)) }
            keepDraft()
        }
    }

    /// C09/C10; nil means no voice note.
    var voice: ReviewVoiceNote? {
        didSet { keepDraft() }
    }

    /// N13 (TR01): the ends from Trim; N25 (FX02) the look; nil: as taken.
    var edits: MomentEdits? {
        didSet {
            if edits?.look != oldValue?.look {
                // The strength slider changes it many times a second: the draft is written once it rests.
                keepDraftSoon()
                showLook()
            } else {
                keepDraft()
            }
            // The preview plays the new seconds.
            let duration = video?.duration ?? 0
            if EditTimeline(edits: edits, duration: duration) != EditTimeline(edits: oldValue, duration: duration), playback != nil {
                stopPlayback()
                Task { await startPlayback() }
            }
        }
    }

    /// N25 (FX02): the look drawn over the take; the files stay as they are.
    var look: VideoLook? {
        get { edits?.look }
        set {
            var changed = edits ?? MomentEdits()
            changed.look = newValue.flatMap { $0.isNone ? nil : $0 }
            edits = changed.isEmpty ? nil : changed
        }
    }

    /// The stills in the look; the plain ones until they're drawn.
    private(set) var lookedMain: UIImage?
    private(set) var lookedSelfie: UIImage?
    var shownMain: UIImage? { look == nil ? main : lookedMain ?? main }
    var shownSelfie: UIImage? { look == nil ? selfie : lookedSelfie ?? selfie }
    @ObservationIgnored let liveLook = LiveLook()
    @ObservationIgnored private var isDrawingLook = false
    @ObservationIgnored private var drawsAgain = false

    private func showLook() {
        liveLook.current = look
        drawStills()
        guard let playback else { return }
        Task {
            await addLook(to: playback)
            redrawPaused(playback)
        }
    }

    /// A video plays plain until its first look: drawn through Core Image, every frame costs battery (P15.7).
    private func addLook(to player: ViewerVideoPlayer) async {
        guard look != nil, let duration = video?.duration else { return }
        for item in [player.main.currentItem, player.hasSelfie ? player.selfie.currentItem : nil].compactMap(\.self) where item.videoComposition == nil {
            let composition = await VideoComposer.liveLookComposition(for: item.asset, edits: edits, duration: duration, look: liveLook)
            if item.videoComposition == nil { item.videoComposition = composition }
        }
    }

    /// A paused video draws its frame again in the new look.
    private func redrawPaused(_ playback: ViewerVideoPlayer) {
        if !playback.isPlaying {
            // A fresh composition: the player can't keep the frame it drew in the old look.
            for item in [playback.main.currentItem, playback.hasSelfie ? playback.selfie.currentItem : nil].compactMap(\.self) {
                item.videoComposition = item.videoComposition?.mutableCopy() as? AVVideoComposition
            }
            playback.main.seek(to: playback.main.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
            if playback.hasSelfie { playback.selfie.seek(to: playback.selfie.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) }
        }
    }

    /// The stills in the look, one drawing at a time: a drag of the slider draws the place it's at when the last one
    /// is done, not every place on the way.
    private func drawStills() {
        drawsAgain = true
        guard !isDrawingLook else { return }
        isDrawingLook = true
        Task {
            defer { isDrawingLook = false }
            // Asked for again meanwhile: another place of the slider, or the selfie was read.
            while drawsAgain, let look {
                drawsAgain = false
                let main = main?.cgImage, selfie = selfie?.cgImage
                let (lookedMain, lookedSelfie) = await Task.detached(priority: .userInitiated) {
                    (main.map { LookFilter.image($0, look: look) }, selfie.map { LookFilter.image($0, look: look) })
                }.value
                self.lookedMain = lookedMain.map { UIImage(cgImage: $0) }
                self.lookedSelfie = lookedSelfie.map { UIImage(cgImage: $0) }
            }
            if look == nil {
                lookedMain = nil
                lookedSelfie = nil
            }
        }
    }

    /// N13: Keep the whole video was off: Save cuts the files to the ends.
    var cutsOnSave = false {
        didSet { keepDraft() }
    }

    /// C11; nil means no place.
    var place: ReviewPlace? {
        didSet { keepDraft() }
    }

    /// A place or "No place" was picked: a late location fix no longer fills it in.
    private(set) var placeWasChosen = false {
        didSet { keepDraft() }
    }

    /// C11's current location row: the city this iPhone is in now.
    private(set) var currentPlace: ReviewPlace?
    private(set) var isLocating = false
    /// C11's nearby rows, looked up when the sheet first shows after a fix.
    private(set) var nearby: [PlaceSuggestion] = []
    private var fix: GeoPoint?
    private var nearbyFix: GeoPoint?
    /// A new capture takes the city by itself once location is allowed; a review restored after a relaunch doesn't,
    /// since the iPhone may have moved since.
    private let fillsPlace: Bool

    private let drafts: ReviewDraftStore?
    private let services: VoiceServices
    private let places: PlaceServices

    /// Where the window's frame sits in the shown media, reported by the view; the moment is composed with it.
    var windowFrame: SelfieWindowFrame?
    private(set) var main: UIImage?
    private(set) var selfie: UIImage?
    /// Both streams in step on the card, round and round, as the viewer plays them (U42).
    private(set) var playback: ViewerVideoPlayer?
    /// A video plays on the card on its own; snapshots keep its first frame, whenever they're taken (P5.5).
    var autoplays = true
    /// C10 waveform, one level (0...1) per bar.
    private(set) var voiceLevels: [Float] = []
    private(set) var playsVoice = false
    /// The voice note being recorded, while its sheet is up.
    @ObservationIgnored private weak var voiceRecording: VoiceRecording?
    /// Made on the first play, not with the screen: every AVPlayer starts its own playback machinery at once, and most
    /// screens never play their voice note (snapshot runs made hundreds and ran out of threads).
    @ObservationIgnored private var madeVoicePlayer: AVPlayer?
    var voicePlayer: AVPlayer {
        if let madeVoicePlayer { return madeVoicePlayer }
        let player = AVPlayer()
        madeVoicePlayer = player
        return player
    }
    private var voiceEndObserver: (any NSObjectProtocol)?
    private var transcription: Task<Void, Never>?

    /// A new capture; with `drafts` it is kept on disk until saved or retaken.
    init(
        capture: CaptureResult, promptID: UUID? = nil, repeatOf: UUID? = nil, drafts: ReviewDraftStore? = nil,
        voice services: VoiceServices = .simulated, places: PlaceServices = .simulated
    ) {
        self.capture = capture
        self.promptID = promptID
        self.repeatOf = repeatOf
        self.drafts = drafts
        self.services = services
        self.places = places
        fillsPlace = true
        momentID = UUID()
        window = capture.window ?? CameraSettings.SelfieWindow()
        // N23: a Slow-mo clip plays its middle half slowly until the person moves the ends.
        edits = capture.edits
        drafts?.claim.writer = self
        keepDraft()
    }

    /// The review iOS closed mid-way, as it was.
    init(draft: ReviewDraft, drafts: ReviewDraftStore?, voice services: VoiceServices = .simulated, places: PlaceServices = .simulated) {
        capture = draft.capture
        promptID = draft.promptID
        repeatOf = draft.repeatOf
        tags = draft.tags ?? []
        mood = draft.mood
        self.drafts = drafts
        self.services = services
        self.places = places
        fillsPlace = false
        momentID = draft.momentID ?? UUID()
        place = draft.place
        placeWasChosen = draft.placeWasChosen
        window = draft.window
        caption = draft.caption
        note = draft.note
        voice = draft.voice
        edits = draft.edits
        cutsOnSave = draft.cutsOnSave ?? false
        drafts?.claim.writer = self
        if let voice = draft.voice {
            voiceLevels = VoiceWaveform.read(voice.url, bars: Self.voiceBars)?.levels ?? []
            transcribe()
        }
    }

    /// Something Retake would throw away besides the capture: a place counts once it was picked, not the city found
    /// by itself.
    var hasAnnotations: Bool { !note.isEmpty || voice != nil || hasCaption || hasChosenPlace || !tags.isEmpty || mood != nil }

    var hasCaption: Bool { !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasChosenPlace: Bool { placeWasChosen && place != nil }

    /// Retaken or saved: the draft file belongs to the next capture now, and a lookup still finishing for this one
    /// mustn't write over it.
    private var isFinished = false

    /// Only the newest Review writes the draft: one left open behind a link, its draft reopened (or retaken and
    /// followed by the next capture) since, mustn't write over it when a late lookup lands.
    private func keepDraft() {
        draftTask?.cancel()
        guard !isFinished, let drafts, drafts.claim.writer === self else { return }
        // Nor bring back one whose files are gone.
        guard FileManager.default.fileExists(atPath: capture.mainURL.path) else { return }
        drafts.save(ReviewDraft(
            capture: capture, caption: caption, note: note, window: window, promptID: promptID, repeatOf: repeatOf,
            tags: tags.isEmpty ? nil : tags, mood: mood, voice: voice, place: place, placeWasChosen: placeWasChosen,
            momentID: momentID, edits: edits, cutsOnSave: cutsOnSave ? true : nil
        ))
    }

    private func keepDraftSoon() {
        draftTask?.cancel()
        draftTask = Task {
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            keepDraft()
        }
    }

    @ObservationIgnored private var draftTask: Task<Void, Never>?

    /// The pending draft is done with: the moment was saved.
    func clearDraft() {
        isFinished = true
        stopVoice()
        if drafts == nil, let voice { try? FileManager.default.removeItem(at: voice.url) }
        // A save that ended after its Review was left: the draft there may be the next capture's by now.
        if let drafts, let onDisk = drafts.load(), onDisk.capture.mainURL.lastPathComponent != capture.mainURL.lastPathComponent { return }
        drafts?.clear()
    }

    // MARK: Place

    /// One fix and its city, once per review. Call only with location allowed. With S05's Save a place off,
    /// this iPhone's position isn't asked for at all; a place can still be picked by name.
    func locate() async {
        let privacy = places.privacy()
        guard privacy.savesPlace, fix == nil, !isLocating else { return }
        isLocating = true
        defer { isLocating = false }
        guard let fix = try? await places.location.currentLocation(), !isFinished else { return }
        self.fix = fix
        let city = await places.lookup.city(at: fix)
        guard !isFinished else { return }
        currentPlace = ReviewPlace.current(city: city, at: fix, precision: privacy.precision)
        if fillsPlace, !placeWasChosen, place == nil { place = currentPlace }
    }

    /// A row in C11; nil is "No place".
    func choose(_ place: ReviewPlace?) {
        self.place = place
        placeWasChosen = true
    }

    /// Up to three places around the fix, once per fix.
    func loadNearby() async {
        guard let fix, nearbyFix != fix else { return }
        nearbyFix = fix
        nearby = Array(await places.lookup.nearby(fix).prefix(3))
    }

    func searchPlaces(_ text: String) async -> [PlaceSuggestion] {
        await places.lookup.search(text, near: fix)
    }

    func recentPlaces() -> [RecentPlace] {
        places.recents()
    }

    // MARK: Voice note

    /// A recorder for C09, writing next to the capture.
    func makeVoiceRecording() throws -> VoiceRecording {
        let url = try drafts?.newVoiceURL() ?? CaptureFiles.temporaryURL("m4a")
        Task { [transcriber = services.transcriber] in await transcriber.prepare() }
        let recording = VoiceRecording(recorder: services.makeRecorder(), url: url, limit: Self.voiceLimit)
        voiceRecording = recording
        return recording
    }

    /// A finished C09 recording becomes the voice note, in place of any earlier one. Under half a second is dropped.
    func addVoice(at url: URL, recordedAt: Date) {
        guard let read = VoiceWaveform.read(url, bars: Self.voiceBars), read.duration >= 0.5 else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        removeVoice()
        voiceLevels = read.levels
        voice = ReviewVoiceNote(url: url, duration: read.duration, recordedAt: recordedAt)
        transcribe()
    }

    func removeVoice() {
        stopVoice()
        transcription?.cancel()
        transcription = nil
        if let voice { try? FileManager.default.removeItem(at: voice.url) }
        voice = nil
        voiceLevels = []
    }

    /// Save doesn't wait for the words: what isn't done yet is worked out into the saved note (rev-capture 18).
    /// The words as Review shows them, once worked out.
    func finishTranscription() async {
        await transcription?.value
    }

    func cancelTranscription() {
        transcription?.cancel()
        transcription = nil
    }

    private func transcribe() {
        guard let voice, voice.transcript == nil else { return }
        let url = voice.url
        let transcriber = services.transcriber
        transcription = Task { [weak self] in
            let text = await transcriber.transcribe(url)
            guard let self, !Task.isCancelled, self.voice?.url == url, let text else { return }
            self.voice?.transcript = text
        }
    }

    /// Play from the start, pause, or carry on. The video pauses while the voice note plays.
    func toggleVoice() {
        guard let voice else { return }
        if playsVoice {
            voicePlayer.pause()
            playsVoice = false
            return
        }
        playback?.pause()
        if voicePlayer.currentItem == nil {
            let item = AVPlayerItem(url: voice.url)
            if let voiceEndObserver { NotificationCenter.default.removeObserver(voiceEndObserver) }
            voiceEndObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopVoice() }
            }
            voicePlayer.replaceCurrentItem(with: item)
        }
        playsVoice = true
        Task {
            await SoundSession.play(.spokenAudio)
            if playsVoice { voicePlayer.play() }
        }
    }

    private func pauseVoice() {
        guard playsVoice else { return }
        voicePlayer.pause()
        playsVoice = false
    }

    func stopVoice() {
        madeVoicePlayer?.pause()
        madeVoicePlayer?.replaceCurrentItem(with: nil)
        playsVoice = false
        // Its item is gone: the observer for its end goes too, not left behind with each Review (rev-capture).
        if let voiceEndObserver { NotificationCenter.default.removeObserver(voiceEndObserver) }
        voiceEndObserver = nil
    }

    /// How much of the voice note has played, 0...1.
    var voiceProgress: Double {
        guard let voice, voice.duration > 0, let player = madeVoicePlayer, player.currentItem != nil else { return 0 }
        return min(1, max(0, player.currentTime().seconds / voice.duration))
    }

    var hasSelfie: Bool { capture.selfieURL != nil }

    var video: CapturedVideo? {
        if case let .video(video) = capture.media { video } else { nil }
    }

    /// C13d: why the recording stopped early.
    var interruption: CaptureInterruption? { video?.interruption }

    /// Whole seconds an interrupted recording kept ("Save 6 seconds", "at 0:06").
    var keptSeconds: Int { max(1, Int((video?.duration ?? 0).rounded())) }

    /// Width / height of the shape it was recorded in (C.5): the middle of the main frame, as the camera showed it.
    var aspectRatio: CGFloat {
        capture.format.aspectRatio
    }

    /// First frames for the still view. The selfie is taken where it lines up with the main frame's start.
    func load() async {
        main = await Self.still(capture.mainURL, maxPixelSize: 2048, at: 0)
        if let selfieURL = capture.selfieURL {
            selfie = await Self.still(selfieURL, maxPixelSize: 600, at: max(0, -(video?.selfieOffset ?? 0)))
        }
        // A draft reopened with a look.
        if look != nil { showLook() }
    }

    /// Plays a video on the card from the start, with sound, once both streams are ready.
    func startPlayback() async {
        guard autoplays, let video, playback == nil else { return }
        let timeline = EditTimeline(edits: edits, duration: video.duration)
        let player = ViewerVideoPlayer(duration: timeline.duration)
        player.timeline = timeline
        playback = player
        let main = AVURLAsset(url: video.mainURL)
        var selfie: AVPlayerItem?
        if let selfieURL = video.selfieURL, let duration = try? await main.load(.duration),
           let stream = try? await VideoComposer.selfieStream(selfieURL, offset: video.selfieOffset, mainDuration: duration, edits: edits) {
            selfie = AVPlayerItem(asset: stream)
        }
        // The voice note pauses whenever the video starts, however it was started.
        player.willPlay = { [weak self] in self?.pauseVoice() }
        // N13: the kept seconds.
        let played = (try? await VideoComposer.mainStream(video.mainURL, edits: edits)) ?? main
        let mainItem = AVPlayerItem(asset: played)
        await player.load(main: mainItem, selfie: selfie)
        // N25: the look as Look sets it, without starting again.
        await addLook(to: player)
        // Saved or retaken meanwhile: this player is done with.
        guard playback === player else { return player.stop() }
        // Not over a voice note playing or being recorded: its audio session stays as it is.
        guard !playsVoice, voiceRecording?.isFinished != false else { return }
        player.play()
    }

    func stopPlayback() {
        playback?.stop()
        playback = nil
    }

    /// What Save keeps.
    var momentDraft: MomentDraft {
        MomentDraft(
            capture: capture, caption: caption, note: note, window: hasSelfie ? windowFrame : nil, promptID: promptID, voice: voice,
            place: place, repeatOf: repeatOf, tags: tags, mood: mood, momentID: momentID, edits: edits
        )
    }

    /// Retake / Record again: nothing is kept.
    func discard() {
        isFinished = true
        stopPlayback()
        removeVoice()
        capture.discardFiles()
        drafts?.clear()
    }

    /// N13 (TR01): what Trim opens with; nil for a photo.
    func trimSession() -> TrimSession? {
        guard let video else { return nil }
        var asFilmed = timing(video)
        asFilmed.edits = edits?.look.map { MomentEdits(look: $0) }
        // Its pieces were placed on the format's frame.
        asFilmed.format = capture.format
        let model = TrimModel(duration: video.duration, hasSelfie: video.selfieURL != nil, edits: edits)
        // Opened again, the switch is as it was left.
        model.keepsWhole = !cutsOnSave
        return TrimSession(
            id: momentID,
            model: model,
            video: MomentTrimView.Video(mainURL: video.mainURL, selfieURL: video.selfieURL, timing: asFilmed, pixelSize: .zero)
        )
    }

    /// Trim's Done.
    func trim(with model: TrimModel, cut: Bool) {
        let kept = model.edits(edits ?? MomentEdits())
        cutsOnSave = cut && !model.isWhole
        edits = kept.isEmpty ? nil : kept
    }

    /// What a saved video needs to play composed again.
    func timing(_ video: CapturedVideo) -> VideoTiming {
        VideoTiming(
            duration: video.duration, selfieOffset: video.selfieOffset, hasAudio: video.hasAudio,
            mainPosition: video.mainPosition, window: video.selfieURL == nil ? nil : windowFrame,
            halves: capture.isHalves ? capture.format : nil, pieces: capture.pieces
        )
    }

    /// An upright still of a photo, or of a video at `seconds`.
    nonisolated static func still(_ url: URL, maxPixelSize: Int, at seconds: TimeInterval) async -> UIImage? {
        // Decoded now, on the decoding queue: a lazy image would be decoded wherever it is first drawn or encoded,
        // e.g. on the main thread writing a thumbnail, where the simulator's software HEIC decoder hung (CI 2026-12-04).
        if let image = await ImageDecoding.thumbnail(url, maxPixelSize: maxPixelSize, cacheImmediately: true) {
            return UIImage(cgImage: image)
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        guard let (image, _) = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else { return nil }
        return UIImage(cgImage: image)
    }
}
