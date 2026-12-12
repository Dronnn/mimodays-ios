import AVFoundation
import Speech
import Synchronization

/// Records a voice note: AAC in an .m4a, mono. Kept apart from a clip's own sound (doc 01 §Voice).
@MainActor
public protocol VoiceRecorder: AnyObject {
    /// The iPhone's sound made ready to record, off the main thread; `start` follows. `stop()` gives it back.
    func prepare() async
    /// Starts a new recording at `url`; it stops by itself at `limit` seconds.
    func start(to url: URL, limit: TimeInterval) throws
    /// Seconds recorded so far; keeps the last value once stopped.
    var elapsed: TimeInterval { get }
    /// The input level right now, 0...1.
    var level: Float { get }
    /// False once stopped: by `stop()`, at the limit, or by an interruption such as a call. Still true while paused.
    var isRecording: Bool { get }
    /// P2.3: paused, the file open; `resume()` goes on in the same file.
    var isPaused: Bool { get }
    func pause()
    func resume()
    /// Ends the recording and closes the file.
    func stop()
}

public extension VoiceRecorder {
    func prepare() async {}
    var isPaused: Bool { false }
    func pause() {}
    func resume() {}
}

public enum VoiceRecorderError: Error {
    case couldNotStart
}

/// The app's audio session, changed on one queue of its own and in order: a change waits for the audio server and held
/// the main thread up for it (Andrew's device, 2026-12-12).
public enum SoundSession {
    private static let queue = DispatchQueue(label: "MimoDays.sound-session", qos: .userInitiated)
    /// Counts what needs the session: a release asked for before the last one is dropped.
    private static let claims = Mutex(0)

    private static func claim() { claims.withLock { $0 += 1 } }

    /// Heard with the ring/silent switch on silent too: it's something the person asked to play. The player activates it.
    public static func play(_ mode: AVAudioSession.Mode) {
        claim()
        queue.async { playNow(mode) }
    }

    /// The same, done when this returns.
    public static func play(_ mode: AVAudioSession.Mode) async {
        claim()
        await withCheckedContinuation { continuation in
            queue.async {
                playNow(mode)
                continuation.resume()
            }
        }
    }

    private static func playNow(_ mode: AVAudioSession.Mode) {
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playback || session.mode != mode else { return }
        try? session.setCategory(.playback, mode: mode)
    }

    public static func record() async {
        claim()
        await withCheckedContinuation { continuation in
            queue.async {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
                try? session.setActive(true)
                continuation.resume()
            }
        }
    }

    /// Other apps' sound resumes.
    public static func release() {
        let claim = claims.withLock { $0 }
        queue.async {
            guard claims.withLock({ $0 }) == claim else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// What the session was before a take.
    public static func restore(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode) {
        queue.async { try? AVAudioSession.sharedInstance().setCategory(category, mode: mode) }
    }
}

@MainActor
public final class AVVoiceRecorder: VoiceRecorder {
    private var recorder: AVAudioRecorder?
    private var isPrepared = false
    private var lastElapsed: TimeInterval = 0
    private var limit: TimeInterval = 0
    public private(set) var isPaused = false

    public init() {}

    public func prepare() async {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        isPrepared = true
        await SoundSession.record()
    }

    private func release() {
        guard isPrepared else { return }
        isPrepared = false
        SoundSession.release()
    }

    /// Only once the microphone is allowed: recording before would raise the system prompt without our explainer.
    public func start(to url: URL, limit: TimeInterval) throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw VoiceRecorderError.couldNotStart }
        do {
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ])
            recorder.isMeteringEnabled = true
            // The limit is kept here, not by record(forDuration:): a pause mustn't count towards it. Checked when
            // polled (VoiceRecording every 50 ms), so a take can run over by about one poll.
            guard recorder.record() else { throw VoiceRecorderError.couldNotStart }
            self.recorder = recorder
            self.limit = limit
            lastElapsed = 0
            isPaused = false
        } catch {
            // Nothing recorded: the session goes back, so other audio resumes, and no partial file is left (rev-capture).
            release()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// When a take was last running (read every poll): what closes after a while untouched waits for it.
    public private(set) static var lastActive = Date.distantPast

    public var elapsed: TimeInterval {
        if let recorder, recorder.isRecording {
            Self.lastActive = Date()
            lastElapsed = min(limit, recorder.currentTime)
            if recorder.currentTime >= limit { stop() }
        }
        return lastElapsed
    }

    public var level: Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        // -50 dB and below reads as silence.
        return max(0, min(1, (recorder.averagePower(forChannel: 0) + 50) / 50))
    }

    /// An interruption (a call) stops the recorder underneath. Paused, it's still this recording: going on after an
    /// interruption fails and ends it, keeping what was recorded.
    public var isRecording: Bool {
        guard let recorder else { return false }
        return recorder.isRecording || isPaused
    }

    public func pause() {
        // Reading the time may end a take that reached its limit.
        _ = elapsed
        guard let recorder, recorder.isRecording else { return }
        recorder.pause()
        isPaused = true
    }

    public func resume() {
        guard let recorder, isPaused else { return }
        isPaused = false
        if !recorder.record() { stop() }
    }

    public func stop() {
        // Prepared but never started: the session goes back all the same.
        defer { release() }
        guard let recorder else { return }
        if recorder.isRecording { lastElapsed = min(limit, recorder.currentTime) }
        isPaused = false
        recorder.stop()
        self.recorder = nil
    }
}

/// Previews, tests and the simulator: a soft tone as long as the "recording" ran.
@MainActor
public final class SimulatedVoiceRecorder: VoiceRecorder {
    private let now: () -> Date
    private var startedAt: Date?
    private var url: URL?
    private var limit: TimeInterval = 0
    private var stoppedAt: TimeInterval?
    /// Time spent paused before the current stretch, and when the pause now under way began.
    private var pausedFor: TimeInterval = 0
    private var pausedSince: Date?

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    public func start(to url: URL, limit: TimeInterval) throws {
        self.url = url
        self.limit = limit
        startedAt = now()
        stoppedAt = nil
        pausedFor = 0
        pausedSince = nil
    }

    public var elapsed: TimeInterval {
        if let stoppedAt { return stoppedAt }
        guard let startedAt else { return 0 }
        let paused = pausedFor + (pausedSince.map { now().timeIntervalSince($0) } ?? 0)
        // A clock set back mid-recording reads as no time, never less (rev-capture).
        return max(0, min(limit, now().timeIntervalSince(startedAt) - paused))
    }

    public var level: Float {
        isRecording && !isPaused ? Float(0.45 + 0.35 * sin(elapsed * 7)) : 0
    }

    public var isRecording: Bool { startedAt != nil && stoppedAt == nil && elapsed < limit }
    public var isPaused: Bool { pausedSince != nil }

    public func pause() {
        guard isRecording, pausedSince == nil else { return }
        pausedSince = now()
    }

    public func resume() {
        guard let pausedSince else { return }
        pausedFor += now().timeIntervalSince(pausedSince)
        self.pausedSince = nil
    }

    public func stop() {
        guard let url, stoppedAt == nil else { return }
        let seconds = max(0.5, elapsed)
        stoppedAt = seconds
        pausedSince = nil
        try? Self.writeTone(to: url, seconds: seconds)
    }

    static func writeTone(to url: URL, seconds: TimeInterval) throws {
        let rate = 16_000.0
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        ])
        let frames = AVAudioFrameCount(seconds * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return }
        for frame in 0 ..< Int(frames) {
            let time = Double(frame) / rate
            samples[frame] = Float(0.2 * sin(2 * .pi * 220 * time) * (0.5 + 0.5 * sin(time * 7)))
        }
        buffer.frameLength = frames
        try file.write(from: buffer)
    }
}

// MARK: Transcription

/// Words from a voice note, worked out on this iPhone; the audio never leaves it.
public protocol VoiceTranscriber: Sendable {
    /// Asks iOS for the on-device speech model if it isn't there yet (a one-time download), without waiting.
    func prepare() async
    /// Nil when it can't: before iOS 26, an unsupported language, the model not ready yet, or no words heard.
    func transcribe(_ url: URL) async -> String?
}

/// SpeechAnalyzer, iOS 26 and later (Andrew, 2026-11-13: older systems get no transcript).
public struct OnDeviceTranscriber: VoiceTranscriber {
    /// The languages to try, in order: the voice-note language chosen in Settings (2026-12-04), MimoDays' own, then
    /// the iPhone's (2026-12-02).
    private let locales: @Sendable () -> [Locale]

    public init(locales: @escaping @Sendable () -> [Locale] = { TranscriptLanguage.shared.locales() }) {
        self.locales = locales
    }

    /// iOS can turn speech in this language into words on this iPhone (iOS 26 and later).
    public static func canTranscribe(_ code: String) async -> Bool {
        guard #available(iOS 26, *) else { return false }
        return await TranscriptionModel.make(for: [Locale(identifier: code)]) != nil
    }

    public func prepare() async {
        let locales = locales()
        guard #available(iOS 26, *), let model = await TranscriptionModel.make(for: locales) else { return }
        // Each language chosen reserves its model and iOS allows only a few: those no longer tried are let go.
        let reserved = await AssetInventory.reservedLocales
        if reserved.count >= AssetInventory.maximumReservedLocales {
            let tried = Set(locales.map { $0.language.languageCode })
            for locale in reserved where !tried.contains(locale.language.languageCode) {
                await AssetInventory.release(reservedLocale: locale)
            }
        }
        _ = try? await AssetInventory.assetInstallationRequest(supporting: [model.module])?.downloadAndInstall()
    }

    public func transcribe(_ url: URL) async -> String? {
        guard #available(iOS 26, *), let model = await TranscriptionModel.make(for: locales()),
              await AssetInventory.status(forModules: [model.module]) == .installed,
              let file = try? AVAudioFile(forReading: url) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [model.module])
        let words = model.words()
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
        }
        let text = (try? await words.value)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}

/// The speech model where iOS has it for the language (9 of ours), else the dictation model (17 with it). Both run
/// on this iPhone and iOS downloads them itself, so MimoDays doesn't grow (Andrew, 2026-12-02).
@available(iOS 26, *)
private enum TranscriptionModel {
    case speech(SpeechTranscriber)
    case dictation(DictationTranscriber)

    /// The first language either model has; a language comes before the model.
    static func make(for locales: [Locale]) async -> Self? {
        for locale in locales {
            if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                return .speech(SpeechTranscriber(locale: supported, preset: .transcription))
            }
            if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
                return .dictation(DictationTranscriber(locale: supported, preset: .longDictation))
            }
        }
        return nil
    }

    var module: any SpeechModule {
        switch self {
        case let .speech(transcriber): transcriber
        case let .dictation(transcriber): transcriber
        }
    }

    func words() -> Task<String, any Error> {
        switch self {
        case let .speech(transcriber):
            Task { try await transcriber.results.reduce(into: "") { $0 += String($1.text.characters) } }
        case let .dictation(transcriber):
            Task { try await transcriber.results.reduce(into: "") { $0 = TranscriptPieces.join($0, String($1.text.characters)) } }
        }
    }
}

/// Dictation hands over its sentences one by one; they're put together with a space where neither side has one.
enum TranscriptPieces {
    static func join(_ text: String, _ piece: String) -> String {
        guard let last = text.last, let first = piece.first, !last.isWhitespace, !first.isWhitespace else { return text + piece }
        return text + " " + piece
    }
}

public struct SimulatedTranscriber: VoiceTranscriber {
    private let text: String?

    public init(text: String? = "Look, the first snow on the balcony") {
        self.text = text
    }

    public func prepare() async {}

    public func transcribe(_: URL) async -> String? { text }
}

// MARK: Waveform

public enum VoiceWaveform {
    /// Length in seconds and `bars` peak levels (0...1, loudest = 1) across the file, for drawing.
    public static func read(_ url: URL, bars: Int) -> (duration: TimeInterval, levels: [Float])? {
        guard bars > 0, let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let perBar = max(1, AVAudioFrameCount(file.length) / AVAudioFrameCount(bars))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: perBar) else { return nil }
        var levels: [Float] = []
        while levels.count < bars, (try? file.read(into: buffer, frameCount: perBar)) != nil, buffer.frameLength > 0,
              let samples = buffer.floatChannelData?[0] {
            var sum: Float = 0
            for index in 0 ..< Int(buffer.frameLength) { sum += samples[index] * samples[index] }
            levels.append((sum / Float(buffer.frameLength)).squareRoot())
        }
        let loudest = levels.max() ?? 0
        if loudest > 0 { levels = levels.map { $0 / loudest } }
        return (Double(file.length) / format.sampleRate, levels)
    }
}
