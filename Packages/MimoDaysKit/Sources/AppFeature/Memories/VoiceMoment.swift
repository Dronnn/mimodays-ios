@preconcurrency import AVFoundation
import Core
import Foundation
import OSLog
import Persistence

/// What the voice note card (C10) plays and removes: Review's voice note, or a voice moment's (P2.3).
@MainActor
protocol VoiceNotePlaying: AnyObject {
    var voiceLevels: [Float] { get }
    var playsVoice: Bool { get }
    /// How much has played, 0...1.
    var voiceProgress: Double { get }
    func toggleVoice()
    func removeVoice()
}

extension ReviewModel: VoiceNotePlaying {}

/// P2.3 §X1: the one voice note of a voice moment, recorded on its screen: kept in a temporary file until the moment
/// is saved, played back, worked out into words, removed or recorded again.
@MainActor
@Observable
final class VoiceTake: VoiceNotePlaying {
    private(set) var voice: ReviewVoiceNote?
    private(set) var voiceLevels: [Float] = []
    private(set) var playsVoice = false
    private let services: VoiceServices
    private var transcription: Task<Void, Never>?
    /// Made on the first play only (snapshot runs made hundreds and ran out of threads).
    @ObservationIgnored private var madePlayer: AVPlayer?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?

    init(services: VoiceServices) {
        self.services = services
    }

    /// Closed without Save, however the sheet closed: the temporary file goes (once saved, it is gone already).
    isolated deinit {
        transcription?.cancel()
        if let voice { try? FileManager.default.removeItem(at: voice.url) }
    }

    /// A recorder writing to a new temporary file, up to a minute.
    func makeRecording() throws -> VoiceRecording {
        let url = try CaptureFiles.temporaryURL("m4a")
        Task { [transcriber = services.transcriber] in await transcriber.prepare() }
        return VoiceRecording(recorder: services.makeRecorder(), url: url, limit: ReviewModel.voiceLimit)
    }

    /// A finished recording becomes the voice note, in place of any earlier one. Under half a second is dropped.
    func add(at url: URL, recordedAt: Date) {
        guard let read = VoiceWaveform.read(url, bars: ReviewModel.voiceBars), read.duration >= 0.5 else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        removeVoice()
        voiceLevels = read.levels
        voice = ReviewVoiceNote(url: url, duration: read.duration, recordedAt: recordedAt)
        let transcriber = services.transcriber
        transcription = Task { [weak self] in
            let text = await transcriber.transcribe(url)
            guard let self, !Task.isCancelled, self.voice?.url == url, let text else { return }
            self.voice?.transcript = text
        }
    }

    func removeVoice() {
        stopVoice()
        transcription?.cancel()
        transcription = nil
        if let voice { try? FileManager.default.removeItem(at: voice.url) }
        voice = nil
        voiceLevels = []
    }

    /// The words as the screen shows them, once worked out.
    func finishTranscription() async {
        await transcription?.value
    }

    /// Saving doesn't wait for the words: they come into the saved note later (rev-capture 18).
    func cancelTranscription() {
        transcription?.cancel()
        transcription = nil
    }

    /// Play from the start, pause, or carry on.
    func toggleVoice() {
        guard let voice else { return }
        let player = madePlayer ?? AVPlayer()
        madePlayer = player
        if playsVoice {
            player.pause()
            playsVoice = false
            return
        }
        if player.currentItem == nil {
            let item = AVPlayerItem(url: voice.url)
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopVoice() }
            }
            player.replaceCurrentItem(with: item)
        }
        playsVoice = true
        Task {
            await SoundSession.play(.spokenAudio)
            if playsVoice { player.play() }
        }
    }

    func stopVoice() {
        madePlayer?.pause()
        madePlayer?.replaceCurrentItem(with: nil)
        playsVoice = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    var voiceProgress: Double {
        guard let voice, voice.duration > 0, let player = madePlayer, player.currentItem != nil else { return 0 }
        return min(1, max(0, player.currentTime().seconds / voice.duration))
    }

    /// Closed without saving: the temporary file goes.
    func discard() {
        removeVoice()
    }
}

extension MomentSaver {
    /// P2.3: a voice moment, saved as a written moment with no words and its one voice note (the few words are the
    /// title). Nothing is saved without the voice note.
    func saveVoice(_ draft: TextMomentDraft, voice: ReviewVoiceNote) async throws -> Moment {
        var written: [String] = []
        do {
            let file = try await store.storeDetached(copyOf: voice.url, in: .originals)
            written.append(file.relativePath)
            let moment = Moment(captured: draft.capturedAt, origin: .manual, mediaType: .text, promptID: nil, createdAt: clock.now())
            let caption = TextMoment.cleaned(draft.caption, limit: TextMoment.captionLimit)
            moment.title = caption.isEmpty ? nil : caption
            moment.tags = draft.tags
            context.insert(moment)
            let transcript = voice.transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
            moment.voiceNotes = [MomentVoiceNote(
                relativePath: file.relativePath, duration: voice.duration, recordedAt: voice.recordedAt,
                transcript: transcript?.isEmpty == false ? transcript : nil
            )]
            if let place = draft.place {
                moment.location = MomentLocation(
                    latitude: place.latitude, longitude: place.longitude, precision: place.precision, source: place.source, placeLabel: place.label
                )
            }
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
            return moment
        } catch {
            Logger(subsystem: "MimoDays", category: "Save").error("Saving a voice moment failed: \(String(describing: error), privacy: .public)")
            written.forEach { try? store.remove($0) }
            throw SaveError.failed
        }
    }
}
