import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI

/// M07: Cancel, Edit moment, Save; the picture and its time (fixed), the caption and note, then voice note, place,
/// collections and favourite, and Delete moment at the bottom.
struct EditMomentView: View {
    @Bindable var model: EditMomentModel
    /// After the moment moved to Recently deleted.
    var onDelete: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.permissions) private var permissions
    @State private var asker = PermissionAsker()
    @Environment(\.openURL) private var openURL
    @State private var confirmsDiscard = false
    @State private var choosesVoice = false
    @State private var choosesPlace = false
    @State private var choosesCollections = false
    @State private var editsTags = false
    @State private var choosesMood = false
    @State private var recording: VoiceRecording?
    /// A take on its way: one at a time, and none once the editor is gone.
    @State private var preparesVoice = false
    @State private var isGone = false
    @State private var microphoneOff = false
    @State private var saveFailed = false
    @State private var confirmsDelete = false
    @State private var deleted = false
    /// N2: the cameras' pictures while the Keep one camera sheet is up.
    @State private var keeping: KeepingImages?
    /// N13.
    @State private var trimming: TrimSession?
    /// N25.
    @State private var lookPicture: UIImage?
    /// The picture in the look being chosen, before Save.
    @State private var lookPreview: UIImage?
    @State private var choosesLook = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, 14)
                captionField
                    .padding(.top, 20)
                noteField
                    .padding(.top, 10)
                rows
                    .padding(.top, 20)
                if !model.isInVault {
                    Button { confirmsDelete = true } label: {
                        Text("Delete moment", bundle: .module)
                    }
                    .buttonStyle(.destructive)
                    .padding(.horizontal, 4)
                    .padding(.top, 74)
                    .accessibilityIdentifier("edit.delete")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) { bar.clearOfBareTopEdge() }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .interactiveDismissDisabled(model.hasChanges)
        .task { await model.loadThumbnail() }
        .onAppear { isGone = false }
        .onDisappear {
            isGone = true
            model.stopVoice()
        }
        .confirmationDialog(Text("Discard your changes?", bundle: .module), isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button(role: .destructive) {
                model.discard()
                dismiss()
            } label: { Text("Discard changes", bundle: .module) }
            Button(role: .cancel) {} label: { Text("Keep editing", bundle: .module) }
        }
        .confirmationDialog(Text("Voice note", bundle: .module), isPresented: $choosesVoice, titleVisibility: .hidden) {
            Button { model.toggleVoice() } label: {
                model.isPlayingVoice ? Text("Stop playing", bundle: .module) : Text("Play voice note", bundle: .module)
            }
            Button { recordVoice() } label: { Text("Record again", bundle: .module) }
            Button(role: .destructive) { model.removeVoice() } label: { Text("Delete voice note", bundle: .module) }
        }
        .sheet(item: $recording) { recording in
            VoiceRecordingSheet(recording: recording, canPause: true) { model.addVoice(at: $0.url, recordedAt: $0.startedAt) }
        }
        .sheet(isPresented: $confirmsDelete, onDismiss: {
            // Closes once the sheet has gone, not while it is still on top.
            guard deleted else { return }
            dismiss()
            onDelete()
        }) {
            DeleteConfirmationSheet(count: 1, parts: model.parts, movieDrafts: model.movieDrafts) {
                deleted = model.delete()
            }
        }
        .sheet(item: $keeping) { images in
            KeepOneCameraSheet(main: images.main, selfie: images.selfie) { camera in
                Task { await model.keepOneCamera(deleting: camera) }
            }
        }
        .sheet(isPresented: $choosesLook) {
            LookSheet(look: $model.look, picture: lookPicture)
        }
        .fullScreenCover(item: $trimming) { session in
            MomentTrimView(model: session.model, video: session.video) { trim, cut in
                Task { await model.trim(with: trim, cut: cut) }
            }
        }
        .sheet(isPresented: $choosesPlace) {
            PlaceSheet(model: model, showsCurrent: false)
        }
        .sheet(isPresented: $choosesCollections) {
            CollectionPickerSheet(library: model.library, selection: $model.collectionIDs)
        }
        .sheet(isPresented: $editsTags) {
            TagEditorSheet(tags: $model.tags, recent: Tags.recent(in: model.library.context))
        }
        .sheet(isPresented: $choosesMood) {
            MoodPickerSheet(mood: $model.mood)
        }
        .permissionExplainers(asker)
        .sheet(isPresented: $microphoneOff) {
            PermissionExplainerView(screen: .microphoneOff) {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } secondary: {
                microphoneOff = false
            }
        }
        .alert(Text("Couldn't save the changes", bundle: .module), isPresented: $saveFailed) {
            Button(role: .cancel) {} label: { Text("Keep editing", bundle: .module) }
        } message: {
            Text("Nothing was changed. Try again in a moment.", bundle: .module)
        }
    }

    /// `Navigation / Editor bar`: Cancel, Edit moment, Save.
    private var bar: some View {
        TitleBar {
            Button(action: cancel) {
                Text("Cancel", bundle: .module)
                    .textStyle(.editorCancel)
                    .foregroundStyle(ColorToken.textBody.color)
                    .frame(minHeight: Size.minimumTapTarget)
            }
            .accessibilityIdentifier("edit.cancel")
        } title: {
            Text("Edit moment", bundle: .module)
                .textStyle(.editorTitle)
                .foregroundStyle(ColorToken.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
        } trailing: {
            Button(action: save) {
                Text("Save", bundle: .module)
                    .textStyle(.editorDone)
                    .foregroundStyle(model.canSave ? ColorToken.textLink.color : ColorToken.textLink.color.opacity(0.4))
                    .frame(minHeight: Size.minimumTapTarget)
            }
            .disabled(model.isSaving || !model.canSave)
            .accessibilityIdentifier("edit.save")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(ColorToken.canvas.color)
    }

    /// N25: the header in the look chosen, at once. With no saved look the thumbnail itself is drawn in it (its
    /// window too); over a saved one, the camera as taken.
    private func previewLook() async {
        guard model.look != model.originalLook else {
            lookPreview = nil
            return
        }
        let base = model.originalLook == nil ? model.thumbnail : lookPicture
        guard let image = base?.cgImage else { return }
        let look = model.look
        let filtered = await Task.detached(priority: .userInitiated) { LookFilter.image(image, look: look) }.value
        guard !Task.isCancelled else { return }
        lookPreview = UIImage(cgImage: filtered)
    }

    /// The picture and when it was taken, which stay as they are.
    private var header: some View {
        HStack(alignment: .top, spacing: 18) {
            // P8.11: a written moment has no picture, only its time.
            if model.mediaType != .text {
                NoteThumbnailBlob()
                    .fill(CameraPalette.thumbnailPlaceholder)
                    .overlay {
                        if let thumbnail = lookPreview ?? model.thumbnail {
                            Image(uiImage: thumbnail).filling().clipShape(NoteThumbnailBlob())
                        }
                    }
                    .frame(width: 94, height: 118)
                    .accessibilityHidden(true)
                    .task(id: model.look) { await previewLook() }
            }
            VStack(alignment: .leading, spacing: 6) {
                MomentViewer.time(model.captured, date: true)
                    .textStyle(.noteMeta)
                    .foregroundStyle(ColorToken.textBody.color)
                if model.mediaType != .text {
                    Group {
                        if model.mediaType == .video {
                            Text("The video and its time can't be changed.", bundle: .module)
                        } else {
                            Text("The photo and its time can't be changed.", bundle: .module)
                        }
                    }
                    .textStyle(.rowCaption)
                    .foregroundStyle(ColorToken.textTertiary.color)
                }
            }
            .padding(.top, model.mediaType == .text ? 0 : 8)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var captionField: some View {
        TextField(text: $model.caption, axis: .vertical) {
            Text("Add a few words (optional)", bundle: .module)
                .foregroundStyle(ColorToken.textTertiary.color)
        }
        .lineLimit(1...4)
        .textStyle(.reviewField)
        .foregroundStyle(ColorToken.textPrimary.color)
        .tint(ColorToken.actionCoral.color)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(minHeight: 60, alignment: .topLeading)
        .background(FieldBlob().fill(ColorToken.surfaceCard.color))
        .accessibilityLabel(Text("Caption", bundle: .module))
        .accessibilityIdentifier("edit.caption")
    }

    private var noteField: some View {
        TextField(text: $model.note, axis: .vertical) {
            Group {
                if model.mediaType == .text {
                    Text("Write what you want to remember…", bundle: .module)
                } else {
                    Text("Add a note", bundle: .module)
                }
            }
            .foregroundStyle(ColorToken.textTertiary.color)
        }
        .lineLimit(2...12)
        .textStyle(.noteBody)
        .foregroundStyle(ColorToken.textPrimary.color)
        .tint(ColorToken.actionCoral.color)
        .onChange(of: model.note) { _, new in
            if new.count > ReviewModel.noteLimit { model.note = String(new.prefix(ReviewModel.noteLimit)) }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(FieldBlob().fill(ColorToken.surfaceCard.color))
        .accessibilityLabel(Text("Note", bundle: .module))
        .accessibilityIdentifier("edit.note")
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if model.mediaType != .text {
                row(icon: .glyphMic, title: Text("Voice note", bundle: .module), id: "edit.voice") {
                    if let voice = model.voice {
                        // While it plays: the time left.
                        let seconds = model.isPlayingVoice ? max(voice.duration - model.voiceTime, 0).rounded(.up) : voice.duration.rounded()
                        Text(Duration.seconds(seconds), format: .time(pattern: .minuteSecond))
                            .monospacedDigit()
                    } else {
                        Text("Add", bundle: .module)
                    }
                } action: {
                    model.voice == nil ? recordVoice() : (choosesVoice = true)
                }
            }
            // N13: a video's ends.
            if model.mediaType == .video, !model.isInVault {
                row(icon: .glyphScissors, title: Text("Trim", bundle: .module), id: "edit.trim") {
                    EmptyView()
                } action: {
                    trimming = model.trimSession()
                }
            }
            // N25 (FX02): a photo's or video's look.
            if model.hasLook {
                row(icon: .glyphLook, title: Text("Look", bundle: .module), id: "edit.look") {
                    (model.look?.kind ?? .none).name
                } action: {
                    Task {
                        lookPicture = await model.lookPicture()
                        choosesLook = true
                    }
                }
            }
            // N2: both cameras: keep one.
            if model.cameras != nil {
                row(icon: .glyphPiP, title: Text("Cameras", bundle: .module, comment: "Edit moment (N2): the row that keeps one of the moment's two cameras"), id: "edit.cameras") {
                    Text("Both", bundle: .module, comment: "Edit moment (N2): the moment has the main camera and the selfie")
                } action: {
                    Task {
                        let images = await model.cameraImages()
                        keeping = KeepingImages(main: images.main, selfie: images.selfie)
                    }
                }
            }
            row(icon: .glyphPin, title: Text("Place", bundle: .module), id: "edit.place") {
                if let label = model.place?.label {
                    Text(label)
                } else {
                    Text("None", bundle: .module)
                }
            } action: {
                choosesPlace = true
            }
            // CC05: after Place.
            row(mark: "#", title: Text("Tags", bundle: .module), id: "edit.tags") {
                if model.tags.isEmpty { Text("None", bundle: .module) } else { Text(verbatim: TagList.text(model.tags)) }
            } action: {
                editsTags = true
            }
            row(title: Text("Mood", bundle: .module), id: "edit.mood") {
                model.mood?.name ?? Text("None", bundle: .module)
            } action: {
                choosesMood = true
            }
            row(icon: .glyphCollection, title: Text("Collections", bundle: .module), id: "edit.collections") {
                collectionNames
            } action: {
                choosesCollections = true
            }
            favoriteRow
        }
        .background(ColorToken.surfaceCard.color, in: HandCutCard())
    }

    /// "Lena's firsts", "Lena's firsts and Walks", or None.
    @ViewBuilder
    private var collectionNames: some View {
        let names = ((try? model.library.context.fetch(FetchDescriptor<MomentCollection>(predicate: #Predicate { !$0.isInVault }, sortBy: [SortDescriptor(\.sortOrder)]))) ?? [])
            .filter { model.collectionIDs.contains($0.id) }
            .map(\.title)
        if names.isEmpty {
            Text("None", bundle: .module)
        } else {
            Text(names, format: .list(type: .and))
        }
    }

    private var favoriteRow: some View {
        Toggle(isOn: $model.isFavorite) {
            HStack(spacing: 14) {
                disc(.glyphHeart)
                Text("Favorite", bundle: .module)
                    .textStyle(.rowTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
            }
        }
        .tint(ColorToken.actionCoral.color)
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 64)
        .accessibilityIdentifier("edit.favorite")
    }

    /// A 64 pt row: peach disc with a glyph, the title, its value and a chevron.
    private func row(
        icon: Icon? = nil, mark: String? = nil, title: Text, id: String, @ViewBuilder value: () -> some View, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if let icon { disc(icon) } else if let mark { markDisc(mark) } else { moodDisc }
                title
                    .textStyle(.rowTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                Spacer(minLength: 8)
                value()
                    .textStyle(.rowCaption)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .lineLimit(1)
                Icon.glyphChevron.image
                    .frame(width: 20, height: 20)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .flipsForRightToLeftLayoutDirection(true)
                    .accessibilityHidden(true)
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
            .frame(minHeight: 64)
            .overlay(alignment: .bottom) {
                ColorToken.separator.color.frame(height: 1).padding(.leading, 64)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    /// The mood row's own face in the disc's place, or the outline face on a peach disc before one is picked.
    @ViewBuilder private var moodDisc: some View {
        if let mood = model.mood {
            MoodFace(mood.face)
                .frame(width: 36, height: 36)
        } else {
            Icon.glyphMood.image
                .resizable()
                .frame(width: 20, height: 20)
                .foregroundStyle(ColorToken.textPrimary.color)
                .frame(width: 36, height: 36)
                .background(ColorToken.accentPeach.color, in: Circle())
                .accessibilityHidden(true)
        }
    }

    /// A disc with a character in the glyph's place: "#".
    private func markDisc(_ mark: String) -> some View {
        Text(verbatim: mark)
            .textStyle(.rowTitle)
            .foregroundStyle(ColorToken.textPrimary.color)
            .frame(width: 36, height: 36)
            .background(ColorToken.accentPeach.color, in: Circle())
            .accessibilityHidden(true)
    }

    private func disc(_ icon: Icon) -> some View {
        icon.image
            .resizable()
            .frame(width: 20, height: 20)
            .foregroundStyle(ColorToken.textPrimary.color)
            .frame(width: 36, height: 36)
            .background(ColorToken.accentPeach.color, in: Circle())
            .accessibilityHidden(true)
    }

    // MARK: Actions

    private func cancel() {
        if model.hasChanges {
            confirmsDiscard = true
        } else {
            dismiss()
        }
    }

    private func save() {
        Task {
            do {
                try await model.save()
                dismiss()
            } catch is CancellationError {
                // Another Save is closing the screen, or the changes were discarded.
            } catch {
                saveFailed = true
            }
        }
    }

    /// Our explainer and the system prompt the first time; once it is off, the way to Settings.
    private func recordVoice() {
        guard !asker.isAsking, !preparesVoice else { return }
        preparesVoice = true
        model.stopVoice()
        Task {
            defer { preparesVoice = false }
            let status = await asker.request(.microphone, using: permissions)
            guard status.isUsable else {
                microphoneOff = true
                return
            }
            guard let recording = try? model.makeVoiceRecording() else { return }
            await recording.prepare()
            guard !isGone, !model.isSaving, self.recording == nil, recording.start() else { return recording.finish() }
            self.recording = recording
        }
    }
}

/// N2: the two pictures the Keep one camera sheet shows.
private struct KeepingImages: Identifiable {
    let id = UUID()
    let main: UIImage?
    let selfie: UIImage?
}
