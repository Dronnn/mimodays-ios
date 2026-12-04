import Core
import DesignSystem
import Persistence
import SwiftUI

/// P3c §W7 MD02/MD03: Cancel, Log a mood, Save; the time, "How are you?", the five faces in a row, a few words if you
/// like, then Place and Tags. Saved as a written moment with the mood and no body. Nothing here asks for the camera,
/// the microphone or Photos.
struct LogMoodView: View {
    @State var model: WriteMomentModel
    /// Called after the save, before the sheet closes.
    var onSaved: @MainActor (Moment) -> Void = { _ in }
    @Environment(\.momentSaver) private var saver
    @Environment(\.mediaLibrary) private var library
    @Environment(\.permissions) private var permissions
    @Environment(\.dismiss) private var dismiss
    @State private var asker = PermissionAsker()
    @State private var locationAllowed = false
    @State private var choosesPlace = false
    @State private var editsTags = false
    @State private var confirmsCancel = false
    @State private var isSaving = false
    @State private var saveFailed = false
    @FocusState private var writesWords: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            bar
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    CaptureTimeLabel(time: model.draft.capturedAt)
                        .textStyle(.noteMeta)
                        .foregroundStyle(ColorToken.textBody.color)
                        .padding(.horizontal, 4)
                    Text("How are you?", bundle: .module, comment: "P3c MD02: Log a mood's question over the five faces")
                        .textStyle(.displaySheet)
                        .foregroundStyle(ColorToken.textPrimary.color)
                        .padding(.horizontal, 4)
                        .padding(.top, 18)
                        .accessibilityAddTraits(.isHeader)
                    Text("Tap the one that fits. Only you see it.", bundle: .module, comment: "P3c MD02: under How are you?")
                        .textStyle(.rowDetail)
                        .foregroundStyle(ColorToken.textSecondary.color)
                        .padding(.horizontal, 4)
                        .padding(.top, 4)
                    faces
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
        // Swiping it away would lose the pick without asking.
        .interactiveDismissDisabled(model.hasEdits)
        .task {
            // Location is never asked for here: only after a tap on Place.
            guard await permissions.status(of: .location).isUsable else { return }
            locationAllowed = true
            await model.locate()
        }
        .sheet(isPresented: $choosesPlace) {
            PlaceSheet(model: model, showsCurrent: locationAllowed)
        }
        .sheet(isPresented: $editsTags) {
            TagEditorSheet(tags: $model.tags, recent: library.map { Tags.recent(in: $0.context) } ?? [])
        }
        .permissionExplainers(asker)
        .confirmationDialog(Text("Discard this mood?", bundle: .module), isPresented: $confirmsCancel, titleVisibility: .hidden) {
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

    /// `Navigation / Editor bar`: Cancel, Log a mood, Save (coral once a face is picked).
    private var bar: some View {
        TitleBar {
            Button(action: cancel) {
                Text("Cancel", bundle: .module)
                    .textStyle(.editorCancel)
                    .foregroundStyle(ColorToken.textBody.color)
                    .frame(minHeight: Size.minimumTapTarget)
            }
            .accessibilityIdentifier("logMood.cancel")
        } title: {
            Text("Log a mood", bundle: .module, comment: "P3c MD01/MD02: Today's Add a moment menu item and the sheet's title")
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
            .disabled(!model.canSave || isSaving)
            .accessibilityIdentifier("logMood.save")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(height: 44)
        // Clear of the sheet's rounded top (Andrew, 2026-12-04: Cancel and Save sat too close to it).
        .padding(.top, 12)
    }

    /// MD02/MD03: the five in a row; the picked one larger in a coral ring, the others faded. With the largest text
    /// sizes the names don't fit five across: as many as fit, in rows.
    @ViewBuilder
    private var faces: some View {
        if typeSize.isAccessibilitySize {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 4, alignment: .top)], spacing: 16) {
                ForEach(Mood.allCases, id: \.self) { mood in
                    faceButton(mood)
                }
            }
        } else {
            HStack(alignment: .top, spacing: 4) {
                ForEach(Mood.allCases, id: \.self) { mood in
                    faceButton(mood)
                }
            }
        }
    }

    private func faceButton(_ mood: Mood) -> some View {
        let isPicked = model.mood == mood
        let isFaded = model.mood != nil && !isPicked
        return Button {
            model.mood = isPicked ? nil : mood
        } label: {
            VStack(spacing: 8) {
                // Up to 72 pt, smaller when five don't fit (a 375 pt phone).
                ZStack {
                    if isPicked {
                        Circle()
                            .fill(ColorToken.accentPeach.color)
                            .overlay(Circle().strokeBorder(ColorToken.actionCoral.color, lineWidth: 3))
                    }
                    MoodFace(mood.face)
                        .padding(isPicked ? 5 : 8)
                }
                .frame(maxWidth: 72)
                .aspectRatio(1, contentMode: .fit)
                .opacity(isFaded ? 0.45 : 1)
                mood.name
                    .textStyle(isPicked ? .reviewChipOn : .reviewChip)
                    .foregroundStyle(isPicked ? ColorToken.textLink.color : ColorToken.textPrimary.color.opacity(isFaded ? 0.6 : 1))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.2), value: model.mood)
        .accessibilityLabel(mood.name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("logMood.\(mood.rawValue)")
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
        .accessibilityIdentifier("logMood.words")
    }

    /// Place, then Tags (each tag once there are some), as in Write a moment.
    @ViewBuilder
    private var chips: some View {
        ReviewChip(icon: .glyphPin, title: model.place.map { $0.label.map { Text($0) } ?? Text("Current location", bundle: .module) } ?? Text("Place", bundle: .module), isFilled: model.place != nil, action: choosePlace)
            .accessibilityLabel(Text("Place", bundle: .module))
            .accessibilityValue(model.place.map { $0.label.map { Text($0) } ?? Text("Current location", bundle: .module) } ?? Text("None", bundle: .module))
            .accessibilityIdentifier("logMood.place")
        if model.tags.isEmpty {
            ReviewChip(mark: "#", title: Text("Tags", bundle: .module)) { editsTags = true }
                .accessibilityIdentifier("logMood.tags")
        } else {
            ForEach(model.tags, id: \.self) { tag in
                ReviewChip(title: Text(verbatim: "#" + tag), isFilled: true) { editsTags = true }
                    .accessibilityLabel(Text("Tags", bundle: .module))
                    .accessibilityValue(Text(verbatim: TagList.text(model.tags)))
            }
            .accessibilityIdentifier("logMood.tags")
        }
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
        if model.hasEdits {
            writesWords = false
            confirmsCancel = true
        } else {
            model.discard()
            dismiss()
        }
    }

    private func save() {
        guard !isSaving, model.canSave else { return }
        isSaving = true
        writesWords = false
        do {
            guard let saver else { throw SaveError.failed }
            let moment = try model.save(with: saver)
            onSaved(moment)
            dismiss()
        } catch {
            saveFailed = true
        }
        isSaving = false
    }
}
