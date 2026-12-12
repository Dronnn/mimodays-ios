import Core
import DesignSystem
import SwiftUI

/// C09 while it records: up to a minute, one bar per 1/54 of it. It stops on a tap, at the limit, when the sheet is
/// swiped away, when the app goes to the background, or when something interrupts (a call); what was recorded is kept
/// every time.
@MainActor
@Observable
final class VoiceRecording: Identifiable {
    static let bars = 54

    let url: URL
    /// How long it can run; the movie editor's voice sets it as it starts, to what's left of the movie.
    var limit: TimeInterval
    let startedAt = Date()
    var elapsed: TimeInterval = 0
    /// One level (0...1) per bar recorded so far, the loudest moment in it.
    var levels: [Float] = []
    private(set) var isFinished = false
    /// P2.3: paused, the same file goes on after it; the limit counts only the time recorded.
    private(set) var isPaused = false
    private let recorder: any VoiceRecorder

    init(recorder: any VoiceRecorder, url: URL, limit: TimeInterval) {
        self.recorder = recorder
        self.url = url
        self.limit = limit
    }

    /// Before `start`; the audio session is changed off the main thread. Not started after all: `finish`.
    func prepare() async {
        await recorder.prepare()
    }

    /// False when the microphone can't start.
    func start() -> Bool {
        (try? recorder.start(to: url, limit: limit)) != nil
    }

    /// Follows the recorder until it stops.
    func run() async {
        while !isFinished, !Task.isCancelled {
            tick()
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func tick() {
        guard !isFinished else { return }
        elapsed = recorder.elapsed
        let bar = limit > 0 ? min(Self.bars, Int(elapsed / limit * Double(Self.bars)) + 1) : Self.bars
        while levels.count < bar { levels.append(0) }
        levels[bar - 1] = max(levels[bar - 1], recorder.level)
        // `limit` can shrink after the start (the movie editor's voice, to what's left of the movie).
        if !recorder.isRecording || elapsed >= limit { finish() }
    }

    func togglePause() {
        guard !isFinished else { return }
        if isPaused { recorder.resume() } else { recorder.pause() }
        isPaused = recorder.isPaused
    }

    func finish() {
        guard !isFinished else { return }
        recorder.stop()
        elapsed = recorder.elapsed
        isPaused = false
        isFinished = true
    }
}

/// `Sheet / Voice note` (C09): title, the minute as bars (coral so far), "0:12 / 1:00", the coral stop button and,
/// for a voice note, Pause beside it (P2.3 §X1 VN02). The movie editor's voice over the movie (F09) uses it too, over
/// the movie's length, without Pause: the movie plays under it.
struct VoiceRecordingSheet: View {
    let recording: VoiceRecording
    var title = Text("Voice note", bundle: .module)
    var canPause = false
    /// Starts the recording once the sheet is up (the movie editor's voice); false closes it. A voice note's recording
    /// has started already.
    var start: (() async -> Bool)?
    /// Once: on Stop, or when the sheet goes away for any other reason.
    let onFinish: (VoiceRecording) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var height: CGFloat = 293
    @State private var ended = false

    var body: some View {
        VStack(spacing: 0) {
            title
                .textStyle(.sheetTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
            WaveformBars(
                levels: recording.levels, count: VoiceRecording.bars, filled: recording.levels.count,
                minHeight: 6, maxHeight: 47, rest: ColorToken.textPrimary.color.opacity(0.28)
            )
            .frame(height: 48)
            .padding(.horizontal, 42)
            .padding(.top, 29)
            .accessibilityHidden(true)
            Text(verbatim: "\(Self.clock(recording.elapsed)) / \(Self.clock(recording.limit))")
                .textStyle(.voiceTimer)
                .monospacedDigit()
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.top, 22)
                .accessibilityHidden(true)
            HStack(spacing: 24) {
                if canPause {
                    VoicePauseButton(recording: recording)
                }
                Button {
                    // Ends here, not once the sheet is gone: a movie voice still getting ready mustn't start meanwhile.
                    end()
                    dismiss()
                } label: {
                    VoiceStopDisc()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Stop recording", bundle: .module))
                .accessibilityValue(Text("\(Self.spoken(recording.elapsed)) of \(Self.spoken(recording.limit))", bundle: .module))
                .accessibilityIdentifier("voice.stop")
                if canPause {
                    // Keeps Stop in the middle.
                    Color.clear.frame(width: VoicePauseButton.size, height: VoicePauseButton.size).accessibilityHidden(true)
                }
            }
            .padding(.top, 12)
            (recording.isPaused ? Text("Recording paused", bundle: .module, comment: "P2.3 VN02b: under the stop button while a voice note is paused") : Text("Tap to stop", bundle: .module))
                .textStyle(.voiceHint)
                .foregroundStyle(ColorToken.textBody.color)
                .padding(.top, 10)
                .accessibilityHidden(true)
        }
        .padding(.top, 24)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .presentationBackground(ColorToken.surfaceSheet.color)
        .task {
            if let start, !(await start()) { return dismiss() }
            await recording.run()
            dismiss()
        }
        .onDisappear { end() }
        // P8.20: the sheet is up only while it records; going to the background would end the take.
        .keepsScreenOn()
        // To the background: kept now, finished and in the draft, before iOS may end the app (rev-capture 16).
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                end()
                dismiss()
            }
        }
    }

    private func end() {
        guard !ended else { return }
        ended = true
        recording.finish()
        onFinish(recording)
    }

    /// "0:12".
    static func clock(_ seconds: TimeInterval) -> String {
        Duration.seconds(Int(seconds.rounded(.down))).formatted(.time(pattern: .minuteSecond).locale(AppLanguage.shared.locale))
    }

    /// "12 seconds", "1 minute".
    static func spoken(_ seconds: TimeInterval) -> String {
        Duration.seconds(Int(seconds.rounded(.down))).formatted(.units(allowed: [.minutes, .seconds], width: .wide).locale(AppLanguage.shared.locale))
    }
}

/// The coral 80 pt stop disc of C09 and VN02.
struct VoiceStopDisc: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(ColorToken.textOnCoral.color)
            .frame(width: 24, height: 24)
            .frame(width: 80, height: 80)
            .background(Circle().fill(ColorToken.actionCoral.color).shadow(color: ColorToken.textLink.color.opacity(0.3), radius: 6, y: 4))
            .contentShape(Circle())
    }
}

/// §X1 VN02/VN02b: a 52 pt paper disc left of Stop; two plum bars while it records, a coral dot to go on once paused.
struct VoicePauseButton: View {
    static let size: CGFloat = 52
    let recording: VoiceRecording

    var body: some View {
        Button { recording.togglePause() } label: {
            Group {
                if recording.isPaused {
                    Circle().fill(ColorToken.actionCoral.color).frame(width: 16, height: 16)
                } else {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).frame(width: 5, height: 18)
                        RoundedRectangle(cornerRadius: 2).frame(width: 5, height: 18)
                    }
                    .foregroundStyle(ColorToken.textPrimary.color)
                }
            }
            .frame(width: Self.size, height: Self.size)
            .background(Circle().fill(ColorToken.surfaceCard.color).shadow(color: ColorToken.textPrimary.color.opacity(0.12), radius: 1.5, y: 1))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recording.isPaused
            ? Text("Go on recording", bundle: .module, comment: "P2.3 VN02b: VoiceOver name of the button that resumes a paused voice note")
            : Text("Pause recording", bundle: .module, comment: "P2.3 VN02: VoiceOver name of the button that pauses a voice note"))
        .accessibilityIdentifier("voice.pause")
    }
}

/// `Review / Voice card` (C10): play, the waveform (coral as it plays), length, remove; the transcript under it.
struct VoiceNoteCard: View {
    let model: any VoiceNotePlaying
    let voice: ReviewVoiceNote

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                playButton
                TimelineView(.animation(paused: !model.playsVoice)) { _ in
                    WaveformBars(
                        levels: model.voiceLevels, count: ReviewModel.voiceBars,
                        filled: Int(model.voiceProgress * Double(ReviewModel.voiceBars)),
                        minHeight: 4, maxHeight: 22, rest: ColorToken.textPrimary.color
                    )
                }
                .frame(height: 22)
                .padding(.leading, 12)
                .accessibilityHidden(true)
                Text(verbatim: VoiceRecordingSheet.clock(voice.duration.rounded()))
                    .textStyle(.reviewChip)
                    .monospacedDigit()
                    .foregroundStyle(ColorToken.textBody.color)
                    .padding(.leading, 7)
                    .accessibilityHidden(true)
                Button { model.removeVoice() } label: {
                    Icon.glyphTrash.image
                        .frame(width: 24, height: 24)
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -10)
                .accessibilityLabel(Text("Delete voice note", bundle: .module))
                .accessibilityIdentifier("review.voice.remove")
            }
            .padding(.top, 14)
            if let transcript = voice.transcript {
                Text("Transcript in quotes: \(transcript)", bundle: .module)
                    .textStyle(.reviewField)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .lineLimit(1)
                    .padding(.leading, 2)
                    .padding(.top, 12)
                    .accessibilityIdentifier("review.voice.transcript")
                Text("Transcribed on this iPhone", bundle: .module)
                    .textStyle(.voiceCredit)
                    .foregroundStyle(ColorToken.textTertiary.color)
                    .padding(.leading, 2)
                    .padding(.top, 10)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.bottom, voice.transcript == nil ? 14 : 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            FieldBlob()
                .fill(ColorToken.surfaceCard.color)
                .shadow(color: CameraPalette.chipText.opacity(0.08), radius: 2, y: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review.voice")
    }

    /// 36 pt coral disc; a play triangle, or two bars while it plays.
    private var playButton: some View {
        Button { model.toggleVoice() } label: {
            Group {
                if model.playsVoice {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5).frame(width: 3.5, height: 12)
                        RoundedRectangle(cornerRadius: 1.5).frame(width: 3.5, height: 12)
                    }
                } else {
                    Icon.glyphPlay.image.frame(width: 20, height: 20)
                }
            }
            .foregroundStyle(ColorToken.textOnCoral.color)
            .frame(width: 36, height: 36)
            .background(Circle().fill(ColorToken.actionCoral.color))
            .frame(width: Size.minimumTapTarget, height: Size.minimumTapTarget)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -4)
        .accessibilityLabel(model.playsVoice ? Text("Pause voice note", bundle: .module) : Text("Play voice note", bundle: .module))
        .accessibilityValue(Text(verbatim: VoiceRecordingSheet.spoken(voice.duration.rounded())))
        .accessibilityIdentifier("review.voice.play")
    }
}

/// 3 pt rounded bars spread evenly across the width; the first `filled` in coral. Bars past `levels` stay flat.
struct WaveformBars: View {
    let levels: [Float]
    let count: Int
    let filled: Int
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let rest: Color

    var body: some View {
        let accent = ColorToken.actionCoral.color
        Canvas { context, size in
            let step = size.width / CGFloat(count)
            for index in 0 ..< count {
                let level = index < levels.count ? CGFloat(levels[index]) : 0
                let height = minHeight + level * (maxHeight - minHeight)
                let bar = CGRect(x: CGFloat(index) * step + (step - 3) / 2, y: (size.height - height) / 2, width: 3, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(index < filled ? accent : rest))
            }
        }
    }
}
