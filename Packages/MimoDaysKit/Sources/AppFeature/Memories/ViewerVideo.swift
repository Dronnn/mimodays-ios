@preconcurrency import AVFoundation
import Core
import DesignSystem
import Observation
import Persistence
import SwiftUI

/// Plays a saved video on the Memory Card: the main stream with its sound, and the selfie stream (when there is
/// one) in step with it for the live window. The two stay separate files; they become one only on export.
@MainActor
@Observable
final class ViewerVideoPlayer {
    let main = AVPlayer()
    /// Made when a selfie stream comes: a Mosaic tile's loop has none (P15.7).
    @ObservationIgnored private(set) lazy var selfie = makeSelfie()
    private(set) var hasSelfie = false
    private(set) var isReady = false
    private(set) var time: Double = 0
    private(set) var duration: Double
    private(set) var isPlaying = false
    /// N13/N23: played seconds to the video's own, for what's timed by the video (its pieces).
    var timeline: EditTimeline?
    /// The video's own second on screen.
    var sourceTime: Double { timeline?.source(time) ?? time }
    /// N13 (TR03): the selfie's own ends; outside them the window is away and the main camera plays on.
    var selfieShown: Bool { timeline?.selfie?.contains(sourceTime) ?? true }
    /// The sound button.
    var isMuted = false {
        didSet { applySound() }
    }

    /// The card's back is showing: it plays on, silent (U35).
    var isOnBack = false {
        didSet { applySound() }
    }

    /// The voice note is playing over it.
    var isDucked = false {
        didSet { applySound() }
    }

    /// Before every start, from a tap or a scrub alike: Review's voice note stops talking over it (rev-capture 17).
    var willPlay: (() -> Void)?
    private var timeObserver: Any?
    private var endObserver: (any NSObjectProtocol)?
    /// A Mosaic piece's loop (U16): no sound, and other apps' sound left alone.
    private let isSilent: Bool

    init(duration: Double, silent: Bool = false) {
        self.duration = duration
        isSilent = silent
        main.isMuted = silent
        // Started together at one host time, which needs players that don't wait on their own.
        main.automaticallyWaitsToMinimizeStalling = false
    }

    private func makeSelfie() -> AVPlayer {
        let player = AVPlayer()
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        return player
    }

    private func applySound() {
        main.isMuted = isSilent || isMuted || isOnBack
        main.volume = isDucked ? 0.2 : 1
    }

    func load(main item: AVPlayerItem, selfie selfieItem: AVPlayerItem?) async {
        main.replaceCurrentItem(with: item)
        if hasSelfie || selfieItem != nil { selfie.replaceCurrentItem(with: selfieItem) }
        hasSelfie = selfieItem != nil
        await Self.ready(item)
        if let selfieItem { await Self.ready(selfieItem) }
        // Scrolled away meanwhile: nothing to watch for a player that's about to stop.
        guard !Task.isCancelled else { return }
        // The file's own length: a moment saved before 1.0.7 with its streams swapped kept the other stream's.
        if item.status == .readyToPlay, item.duration.seconds.isFinite, item.duration.seconds > 0 { duration = item.duration.seconds }
        // A tile's silent loop shows no time: twenty calls a second for each of a dozen tiles would land on the main
        // thread while scrolling (B4).
        if !isSilent {
            timeObserver = main.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    // On its way to where the finger is: `time` is that place already.
                    guard let self, !self.isSeeking else { return }
                    self.time = time.seconds
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            // Round and round for as long as the card is on screen (U35).
            MainActor.assumeIsolated { self?.loop() }
        }
        isReady = item.status == .readyToPlay
    }

    /// Back to the start without a stop: both streams from zero at one host time.
    private func loop() {
        guard isPlaying else { return seek(to: 0) }
        time = 0
        start(at: .zero)
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    /// Both streams start at the same host time from the main one's position.
    func play() {
        guard isReady else { return }
        willPlay?()
        // Still on its way to where the finger let go: from there.
        let from = isSeeking ? CMTime(seconds: time, preferredTimescale: 600) : main.currentTime()
        wantedSeek = nil
        if !isSilent { SoundSession.play(.moviePlayback) }
        start(at: from)
        isPlaying = true
    }

    private func start(at time: CMTime) {
        let hostTime = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(value: 1, timescale: 20))
        main.setRate(1, time: time, atHostTime: hostTime)
        if hasSelfie { selfie.setRate(1, time: time, atHostTime: hostTime) }
    }

    func pause() {
        main.pause()
        isPlaying = false
        guard hasSelfie else { return }
        selfie.pause()
        selfie.seek(to: main.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(to seconds: Double) {
        time = seconds
        wantedSeek = seconds
        if !isSeeking { seekOn() }
    }

    /// Where a scrub wants to be, while the player is still getting to an earlier place: a drag asks for far more places
    /// than can be decoded, and each one asked for would cost a decode in both streams (P15.7).
    @ObservationIgnored private var wantedSeek: Double?
    @ObservationIgnored private var isSeeking = false

    private func seekOn() {
        guard let seconds = wantedSeek else { return }
        wantedSeek = nil
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        if hasSelfie { selfie.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) }
        // An item that isn't ready takes no completion handler.
        guard isReady else { return main.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) }
        isSeeking = true
        main.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.isSeeking = false
                self?.seekOn()
            }
        }
    }

    func stop() {
        pause()
        if let timeObserver { main.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        main.replaceCurrentItem(with: nil)
        if hasSelfie { selfie.replaceCurrentItem(with: nil) }
        isReady = false
        isSeeking = false
        wantedSeek = nil
    }

    /// Until the item is ready or failed, at most a few seconds (local files are ready almost at once).
    private static func ready(_ item: AVPlayerItem) async {
        for _ in 0..<150 where item.status == .unknown {
            // Cancelled, a sleep returns at once: without this the rest of the turns would spin on the main thread.
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return }
        }
    }
}

/// An `AVPlayerLayer` filling its view. `fadesIn`: hidden until its first frame is ready, then faded in, so a loop
/// starting over its still never jumps (B3, Andrew 2026-12-05).
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var fadesIn = false

    func makeUIView(context _: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        if fadesIn { view.fadeInWhenReady() }
        return view
    }

    func updateUIView(_ view: LayerView, context _: Context) {
        view.playerLayer.player = player
    }

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var readiness: NSKeyValueObservation?

        func fadeInWhenReady() {
            guard !playerLayer.isReadyForDisplay else { return }
            playerLayer.opacity = 0
            // `.initial` too: ready between the check and the observer still fades in.
            readiness = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    guard let self, self.playerLayer.opacity == 0 else { return }
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = 0
                    fade.toValue = 1
                    fade.duration = 0.35
                    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    self.playerLayer.opacity = 1
                    self.playerLayer.add(fade, forKey: "fadeIn")
                    self.readiness = nil
                }
            }
        }
    }
}
