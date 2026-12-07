import DesignSystem
import Persistence
import SwiftUI

/// M13's top bar while selecting: Cancel, "N selected", Select all (Deselect all once everything is ticked).
/// Memories, Favorites and Recently deleted share it.
struct SelectBar: View {
    @Binding var selection: Set<UUID>?
    /// Every moment the screen shows, in order.
    let all: [UUID]

    var body: some View {
        let chosen = selection ?? []
        let isAll = !all.isEmpty && chosen.count == all.count
        TitleBar {
            Button { withAnimation(.snappy) { selection = nil } } label: {
                Text("Cancel", bundle: .module).textStyle(.editorCancel).foregroundStyle(ColorToken.textPrimary.color)
            }
            .accessibilityIdentifier("select.cancel")
        } title: {
            Group {
                if chosen.isEmpty {
                    Text("Select moments", bundle: .module)
                } else {
                    Text("\(chosen.count) selected", bundle: .module)
                }
            }
            .textStyle(.editorTitle)
            .foregroundStyle(ColorToken.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("select.count")
        } trailing: {
            Button { selection = isAll ? [] : Set(all) } label: {
                (isAll ? Text("Deselect all", bundle: .module) : Text("Select all", bundle: .module))
                    .textStyle(.editorDone).foregroundStyle(ColorToken.textLink.color)
            }
            .accessibilityIdentifier("select.all")
        }
        .buttonStyle(.plain)
        .frame(minHeight: Size.minimumTapTarget)
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
        .background(ColorToken.canvas.color.ignoresSafeArea())
    }
}

/// "Select" in coral, which starts selecting (M01, M10, M16).
struct SelectButton: View {
    @Binding var selection: Set<UUID>?
    let id: String

    var body: some View {
        Button { withAnimation(.snappy) { selection = [] } } label: {
            Text("Select", bundle: .module)
                .textStyle(.control)
                .foregroundStyle(ColorToken.textLink.color)
                .frame(minHeight: Size.minimumTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// A selectable tile: the tile with M13's circle; a tap ticks it.
struct SelectableTile<Tile: View>: View {
    @Binding var selection: Set<UUID>?
    let id: UUID
    /// The tile's hand-cut shape, for the selection ring.
    let shape: AnyShape
    @ViewBuilder let tile: () -> Tile

    var body: some View {
        let isOn = selection?.contains(id) == true
        Button {
            guard var chosen = selection else { return }
            if chosen.remove(id) == nil { chosen.insert(id) }
            selection = chosen
        } label: {
            tile().overlay { SelectionMark(isOn: isOn, shape: shape) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The bar under a selection: a hairline on top, the screen's own actions, dimmed until something is ticked.
struct SelectActionsBar<Actions: View>: View {
    var isEnabled = true
    let inset: CGFloat
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack { actions() }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.4)
            .padding(.horizontal, inset)
            .frame(minHeight: 56)
            .background {
                ColorToken.canvas.color
                    .overlay(alignment: .top) { ColorToken.separator.color.frame(height: 1) }
                    .ignoresSafeArea()
            }
    }
}

extension View {
    /// M13's Collect, Movie, Export (E02) and Delete under a selection of moments, with their sheets (Memories, Favorites).
    func memoriesSelectActions(model: MemoriesModel, selection: Binding<Set<UUID>?>) -> some View {
        modifier(MemoriesSelectActions(model: model, selection: selection))
    }
}

private struct MemoriesSelectActions: ViewModifier {
    let model: MemoriesModel
    @Binding var selection: Set<UUID>?
    @Environment(AppRouter.self) private var router
    @Environment(MoviePreferences.self) private var moviePreferences: MoviePreferences?
    @Environment(PatternLock.self) private var pattern: PatternLock?
    @Environment(AppLock.self) private var appLock: AppLock?
    @Environment(PrivacyPreferences.self) private var privacy: PrivacyPreferences?
    @Environment(\.locksOpen) private var locksOpen
    /// N27: a movie or export with locked moments in it waits for the pattern.
    @State private var gated: Gated?
    @State private var approved: Gated?
    /// The export open now holds locked moments: it goes when they lock again.
    @State private var exportsLocked = false
    @State private var confirmsDelete = false
    @State private var collects = false
    @State private var collections: Set<UUID> = []
    /// E02.
    @State private var exporting: MomentExportModel?

    /// E02 with S06's "Exact place in exported files".
    private func exportModel(_ ids: [UUID]) -> MomentExportModel {
        MomentExportModel(ids: ids, library: model.library, exactPlace: moviePreferences?.value.exactPlaceInFiles ?? false)
    }

    enum Gated: Identifiable {
        case movie, export
        var id: Self { self }
    }

    /// N27: "share/export ask for the pattern" - movies too.
    private func run(_ action: Gated) {
        guard let chosen = selection else { return }
        if !locksOpen, let pattern, pattern.isSet, model.hasLocked(chosen) {
            gated = action
            return
        }
        switch action {
        case .movie:
            router.open(.newMovie(MovieSourceRule(kind: .selection, momentIDs: Array(chosen))))
            selection = nil
        case .export:
            exportsLocked = model.hasLocked(chosen)
            exporting = exportModel(Array(chosen))
        }
    }

    /// Opened: the locked moments are open until MimoDays leaves; the action goes on once the pad is gone.
    private func opened(_ action: Gated) {
        appLock?.session.open()
        approved = action
        gated = nil
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let chosen = selection {
                    // Both wait for a tick.
                    SelectActionsBar(isEnabled: !chosen.isEmpty, inset: 28) {
                        Button { collects = true } label: { action(.glyphCollection, Text("Collect", bundle: .module)) }
                            .accessibilityIdentifier("select.collect")
                        Spacer()
                        Button { run(.movie) } label: { action(.glyphFilm, Text("Movie", bundle: .module)) }
                            .accessibilityIdentifier("select.movie")
                        Spacer()
                        Button { run(.export) } label: {
                            action(.glyphShare, Text("Export", bundle: .module))
                        }
                        .accessibilityIdentifier("select.export")
                        Spacer()
                        // N27: with a pattern, the chosen moments go to the vault.
                        if pattern?.isSet == true {
                            Button {
                                if model.moveToVault(chosen) { selection = nil }
                            } label: {
                                VStack(spacing: 2) {
                                    VaultGlyph(size: 24)
                                    Text("Vault", bundle: .module).textStyle(.tileBadge)
                                }
                                .foregroundStyle(ColorToken.textPrimary.color)
                                .frame(minWidth: Size.minimumTapTarget, minHeight: Size.minimumTapTarget)
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel(Text("Move to the vault", bundle: .module))
                            .accessibilityIdentifier("select.vault")
                            Spacer()
                        }
                        Button { confirmsDelete = true } label: { action(.glyphTrash, Text("Delete", bundle: .module)) }
                            .accessibilityIdentifier("select.delete")
                    }
                }
            }
            .sheet(isPresented: $confirmsDelete) {
                let chosen = selection ?? []
                DeleteConfirmationSheet(
                    count: chosen.count, parts: model.parts(of: chosen), movieDrafts: model.movieDrafts(using: chosen)
                ) {
                    if model.delete(chosen) { selection = nil }
                }
            }
            .fullScreenCover(item: $gated, onDismiss: {
                guard let action = approved else { return }
                approved = nil
                run(action)
            }) { action in
                if let pattern, let appLock {
                    PatternGate(
                        lock: pattern, title: Text("Draw your pattern", bundle: .module),
                        faceID: privacy?.value.lockedOpenWithFaceID == true ? {
                            Task {
                                let reason = String(appLocalized: "Open locked moments", bundle: .module)
                                if await appLock.confirm(reason) { opened(action) }
                            }
                        } : nil,
                        faceIDName: appLock.biometry.title
                    ) { isOpen in
                        if isOpen { opened(action) } else { gated = nil }
                    }
                }
            }
            .onChange(of: locksOpen) { _, open in
                if !open, exportsLocked { exporting = nil }
            }
            .fullScreenCover(item: $exporting) { export in
                MomentsExportView(model: export) {
                    exporting = nil
                    selection = nil
                }
            }
            .sheet(isPresented: $collects, onDismiss: {
                guard let chosen = selection, !collections.isEmpty else { return }
                model.collect(chosen, into: collections)
                collections = []
                selection = nil
            }) {
                CollectionPickerSheet(library: model.library, selection: $collections)
            }
    }

    private func action(_ icon: Icon, _ title: Text) -> some View {
        VStack(spacing: 2) {
            icon.image.resizable().scaledToFit().frame(width: 24, height: 24).accessibilityHidden(true)
            title.textStyle(.tileBadge)
        }
        .foregroundStyle(ColorToken.textPrimary.color)
        .frame(minWidth: Size.minimumTapTarget, minHeight: Size.minimumTapTarget)
        .contentShape(Rectangle())
    }
}
