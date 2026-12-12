import Core
import DesignSystem
import Persistence
import SwiftUI

/// P2.3 §X1 VN02/VN02b/VN03: Cancel, Voice note, Save; the time, then the recorder, which starts at once (up to a
/// minute, Pause and Stop), or once recorded the voice note card with Record again. A few words if you like, Place
/// and Tags. Saved as a written moment that is only its voice note.
struct VoiceMomentView: View {
    @State var model: WriteMomentModel
    /// Called after the save, before the sheet closes.
    var onSaved: @MainActor (Moment) -> Void = { _ in }
    /// Snapshots: no recording starts by itself.
    var startsRecording = true
    @Environment(\.momentSaver) private var saver
    @Environment(\.mediaLibrary) private var library
    @Environment(\.permissions) private var permissions
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var asker = PermissionAsker()
    @State var recording: VoiceRecording?
    @State private var microphoneOff = false
    @State private var locationAllowed = false
    @State private var choosesPlace = false
    @State private var editsTags = false
    @State private var confirmsCancel = false
    @State private var isSaving = false
    @State private var saveFailed = false
    /// Off once the sheet is gone: a microphone answer that comes later starts nothing.
    @State private var isShown = false
    /// A take on its way: one at a time.
    @State private var preparesVoice = false
    @FocusState private var writesWords: Bool

    private var take: VoiceTake? { model.take }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            bar
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    CaptureTimeLabel(time: model.draft.capturedAt)
                        .textStyle(.noteMeta)
                        .foregroundStyle(ColorToken.textBody.color)
                        .padding(.horizontal, 4)
                    heading
                        .padding(.horizontal, 4)
                        .padding(.top, 18)
                    voice
                        // The take can't be removed or replaced while Save copies it.
                        .disabled(isSaving)
                        .padding(.top, 22)
                    wordsField
                        .padding(.top, 24)
                    ChipFlow(spacing: 8, lineSpacing: 2) { chips }
                        .padding(.top, 12)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .interactiveDismissDisabled(model.hasEdits || recording != nil)
        .task {
            isShown = true
            if startsRecording { record() }
            // Location is never asked for here: only after a tap on Place.
            guard await permissions.status(of: .location).isUsable else { return }
            locationAllowed = true
            await model.locate()
        }
        .task(id: recording?.id) {
            guard let recording else { return }
            await recording.run()
            finish(recording)
        }
        .keepsScreenOn(recording != nil)
        // To the background: what was recorded is kept, as on Review (rev-capture 16).
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, let recording { finish(recording) }
        }
        .onDisappear {
            isShown = false
            if let recording { recording.finish() }
            take?.stopVoice()
        }
        .sheet(isPresented: $choosesPlace) {
            PlaceSheet(model: model, showsCurrent: locationAllowed)
        }
        .sheet(isPresented: $editsTags) {
            TagEditorSheet(tags: $model.tags, recent: library.map { Tags.recent(in: $0.context) } ?? [])
        }
        .permissionExplainers(asker)
        .sheet(isPresented: $microphoneOff) {
            PermissionExplainerView(screen: .microphoneOff) {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } secondary: {
                microphoneOff = false
            }
        }
        .confirmationDialog(Text("Discard this voice note?", bundle: .module), isPresented: $confirmsCancel, titleVisibility: .hidden) {
            Button(role: .cancel) {} label: { Text("Keep it", bundle: .module, comment: "P3c: Log a mood's Cancel, keeps the sheet open") }
            Button(role: .destructive) {
                model.discard()
                dismiss()
            } label: { Text("Discard", bundle: .module) }
        }
        .alert(Text("This moment didn't save", bundle: .module), isPresented: $saveFailed) {
            Button(role: .cancel) {} label: { Text("Not now", bundle: .module) }
            Button { save() } label: { Text("Try again", bundle: .module) }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Nothing is lost. Try again in a moment.", bundle: .module)
        }
    }

    /// `Navigation / Editor bar`: Cancel, Voice note, Save (coral once there is a voice note and nothing records).
    private var bar: some View {
        let canSave = model.canSave && recording == nil
        return TitleBar {
            Button(action: cancel) {
                Text("Cancel", bundle: .module)
                    .textStyle(.editorCancel)
                    .foregroundStyle(ColorToken.textBody.color)
                    .frame(minHeight: Size.minimumTapTarget)
            }
            .accessibilityIdentifier("voiceMoment.cancel")
        } title: {
            Text("Voice note", bundle: .module)
                .textStyle(.editorTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
        } trailing: {
            Button(action: save) {
                Text("Save", bundle: .module)
                    .textStyle(.editorDone)
                    .foregroundStyle(canSave ? ColorToken.textLink.color : ColorToken.textLink.color.opacity(0.4))
                    .frame(minHeight: Size.minimumTapTarget)
            }
            .disabled(!canSave || isSaving)
            .accessibilityIdentifier("voiceMoment.save")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .padding(.top, 12)
    }

    @ViewBuilder
    private var heading: some View {
        let recorded = take?.voice != nil && recording == nil
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if recorded {
                    Text("Got it", bundle: .module, comment: "P2.3 VN03: a voice moment's heading once it is recorded")
                } else {
                    Text("Say it out loud", bundle: .module, comment: "P2.3 VN02: a voice moment's heading while it records")
                }
            }
            .textStyle(.displaySheet)
            .foregroundStyle(ColorToken.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
            Group {
                if recorded {
                    Text("Play it back, or record again.", bundle: .module, comment: "P2.3 VN03: under Got it")
                } else {
                    Text("Up to a minute. Only you hear it.", bundle: .module, comment: "P2.3 VN02: under Say it out loud")
                }
            }
            .textStyle(.rowDetail)
            .foregroundStyle(ColorToken.textSecondary.color)
        }
    }

    /// VN02 while it records, VN03 once recorded, or a record button when nothing is (the microphone was off).
    @ViewBuilder
    private var voice: some View {
        if let recording {
            VoiceMomentRecorder(recording: recording) { finish(recording) }
        } else if let take, let voice = take.voice {
            VStack(spacing: 16) {
                VoiceNoteCard(model: take, voice: voice)
                Button(action: record) {
                    Text("Record it again", bundle: .module, comment: "P2.3 VN03: records a voice moment's voice note again")
                        .textStyle(.editorDone)
                        .foregroundStyle(ColorToken.textLink.color)
                        .frame(minHeight: Size.minimumTapTarget)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("voiceMoment.recordAgain")
            }
        } else {
            VStack(spacing: 10) {
                Button(action: record) {
                    Icon.glyphMic.image
                        .resizable()
                        .scaledToFit()
                        .frame(width: 30, height: 30)
                        .foregroundStyle(ColorToken.textOnCoral.color)
                        .frame(width: 80, height: 80)
                        .background(Circle().fill(ColorToken.actionCoral.color).shadow(color: ColorToken.textLink.color.opacity(0.3), radius: 6, y: 4))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Record a voice note", bundle: .module, comment: "P2.3: VoiceOver name of a voice moment's record button"))
                .accessibilityIdentifier("voiceMoment.record")
                Text("Tap to record", bundle: .module, comment: "P2.3: under a voice moment's record button")
                    .textStyle(.voiceHint)
                    .foregroundStyle(ColorToken.textBody.color)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var wordsField: some View {
        TextField(text: $model.caption, axis: .vertical) {
            Text("A few words, if you like", bundle: .module, comment: "P3c MD02: Log a mood's optional words")
                .foregroundStyle(ColorToken.textTertiary.color)
        }
        .lineLimit(1...3)
        .textStyle(.reviewField)
        .foregroundStyle(ColorToken.textPrimary.color)
        .tint(ColorToken.actionCoral.color)
        .focused($writesWords)
        .submitLabel(.done)
        .onSubmit { writesWords = false }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(minHeight: 52, alignment: .leading)
        .background(FieldBlob().fill(ColorToken.surfaceCard.color))
        .accessibilityLabel(Text("A few words", bundle: .module, comment: "P3c MD02: VoiceOver name of Log a mood's words field"))
        .accessibilityIdentifier("voiceMoment.words")
    }

    /// Place, then Tags (each tag once there are some), as in Log a mood.
    @ViewBuilder
    private var chips: some View {
        ReviewChip(icon: .glyphPin, title: model.place.map { $0.label.map { Text($0) } ?? Text("Current location", bundle: .module) } ?? Text("Place", bundle: .module), isFilled: model.place != nil, action: choosePlace)
            .accessibilityLabel(Text("Place", bundle: .module))
            .accessibilityValue(model.place.map { $0.label.map { Text($0) } ?? Text("Current location", bundle: .module) } ?? Text("None", bundle: .module))
            .accessibilityIdentifier("voiceMoment.place")
        if model.tags.isEmpty {
            ReviewChip(mark: "#", title: Text("Tags", bundle: .module)) { editsTags = true }
                .accessibilityIdentifier("voiceMoment.tags")
        } else {
            ForEach(model.tags, id: \.self) { tag in
                ReviewChip(title: Text(verbatim: "#" + tag), isFilled: true) { editsTags = true }
                    .accessibilityLabel(Text("Tags", bundle: .module))
                    .accessibilityValue(Text(verbatim: TagList.text(model.tags)))
            }
            .accessibilityIdentifier("voiceMoment.tags")
        }
    }

    /// Our explainer and the system prompt the first time; once it is off, the way to Settings.
    private func record() {
        guard !isSaving, recording == nil, !preparesVoice, !asker.isAsking, let take else { return }
        preparesVoice = true
        writesWords = false
        Task {
            defer { preparesVoice = false }
            let status = await asker.request(.microphone, using: permissions)
            guard isShown, scenePhase == .active, recording == nil, !isSaving else { return }
            guard status.isUsable else {
                if status.needsSettings { microphoneOff = true }
                return
            }
            take.stopVoice()
            guard let recording = try? take.makeRecording() else { return }
            await recording.prepare()
            guard isShown, scenePhase == .active, self.recording == nil, !isSaving, recording.start() else { return recording.finish() }
            self.recording = recording
        }
    }

    /// Stopped (a tap, the minute, a call, the background): what was recorded becomes the voice note.
    private func finish(_ recording: VoiceRecording) {
        guard self.recording === recording else { return }
        recording.finish()
        self.recording = nil
        take?.add(at: recording.url, recordedAt: recording.startedAt)
    }

    private func choosePlace() {
        guard !isSaving, !asker.isAsking else { return }
        writesWords = false
        Task {
            let status = await asker.request(.location, using: permissions)
            locationAllowed = status.isUsable
            choosesPlace = true
            if status.isUsable { await model.locate() }
        }
    }

    private func cancel() {
        guard !isSaving else { return }
        if let recording { finish(recording) }
        if model.hasEdits {
            writesWords = false
            confirmsCancel = true
        } else {
            model.discard()
            dismiss()
        }
    }

    private func save() {
        guard !isSaving, model.canSave, recording == nil else { return }
        isSaving = true
        writesWords = false
        Task {
            do {
                guard let saver else { throw SaveError.failed }
                let moment = try await model.saveVoice(with: saver)
                onSaved(moment)
                dismiss()
            } catch {
                saveFailed = true
            }
            isSaving = false
        }
    }
}

/// §X1 VN02/VN02b: the minute as bars (coral so far), "0:12 / 1:00", Pause and Stop, the hint under them.
struct VoiceMomentRecorder: View {
    let recording: VoiceRecording
    let stop: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            WaveformBars(
                levels: recording.levels, count: VoiceRecording.bars, filled: recording.levels.count,
                minHeight: 6, maxHeight: 47, rest: ColorToken.textPrimary.color.opacity(0.28)
            )
            .frame(height: 48)
            .padding(.horizontal, 14)
            .accessibilityHidden(true)
            Text(verbatim: "\(VoiceRecordingSheet.clock(recording.elapsed)) / \(VoiceRecordingSheet.clock(recording.limit))")
                .textStyle(.voiceTimer)
                .monospacedDigit()
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.top, 22)
                .accessibilityHidden(true)
            HStack(spacing: 24) {
                VoicePauseButton(recording: recording)
                Button(action: stop) { VoiceStopDisc() }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Stop recording", bundle: .module))
                    .accessibilityValue(Text(
                        "\(VoiceRecordingSheet.spoken(recording.elapsed)) of \(VoiceRecordingSheet.spoken(recording.limit))", bundle: .module
                    ))
                    .accessibilityIdentifier("voice.stop")
                Color.clear.frame(width: VoicePauseButton.size, height: VoicePauseButton.size).accessibilityHidden(true)
            }
            .padding(.top, 12)
            (recording.isPaused
                ? Text("Recording paused", bundle: .module, comment: "P2.3 VN02b: under the stop button while a voice note is paused")
                : Text("Tap to stop", bundle: .module))
                .textStyle(.voiceHint)
                .foregroundStyle(ColorToken.textBody.color)
                .padding(.top, 10)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }
}
