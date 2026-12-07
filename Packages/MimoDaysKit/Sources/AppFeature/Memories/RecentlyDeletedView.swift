import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI

/// What one moment is made of, so deleting it names only what it has (M15).
struct MomentParts: Equatable {
    var mediaType: MediaType
    var hasSelfie = false
    var hasNote = false
    var hasVoiceNote = false
}

extension MomentParts {
    init(_ moment: Moment) {
        mediaType = moment.mediaType
        hasSelfie = MomentSummary(moment).selfiePath != nil
        hasNote = moment.note?.isEmpty == false
        hasVoiceNote = !moment.voiceNotes.isEmpty
    }

    /// "The photo moves…", or "The video, selfie window and note move…": each part a localized noun, joined by
    /// the locale's own list format.
    var deletionMessage: Text {
        var extras: [String] = []
        if hasSelfie {
            extras.append(String(appLocalized: "Deleted part: selfie window", defaultValue: "selfie window", bundle: .module, comment: "M15: one part of a deleted moment, in a list after The photo or The video"))
        }
        if hasNote {
            extras.append(String(appLocalized: "Deleted part: note", defaultValue: "note", bundle: .module, comment: "M15: one part of a deleted moment, in a list after The photo or The video"))
        }
        if hasVoiceNote {
            extras.append(String(appLocalized: "Deleted part: voice note", defaultValue: "voice note", bundle: .module, comment: "M15: one part of a deleted moment, in a list after The photo or The video"))
        }
        guard !extras.isEmpty else {
            return mediaType == .video
                ? Text("The video moves to Recently deleted. You can bring it back within 30 days.", bundle: .module)
                : Text("The photo moves to Recently deleted. You can bring it back within 30 days.", bundle: .module)
        }
        let main = mediaType == .video
            ? String(appLocalized: "Deleted part: the video", defaultValue: "The video", bundle: .module, comment: "M15: first part of a deleted moment, starting a list such as \"The video, selfie window and note\"")
            : String(appLocalized: "Deleted part: the photo", defaultValue: "The photo", bundle: .module, comment: "M15: first part of a deleted moment, starting a list such as \"The photo, selfie window and note\"")
        let parts = ([main] + extras).formatted(.list(type: .and).locale(AppLanguage.shared.locale))
        return Text("\(parts) move to Recently deleted. You can bring them back within 30 days.", bundle: .module, comment: "M15: %@ is the moment's parts as a list, e.g. \"The photo, selfie window and voice note\"")
    }
}

/// M15: what deleting does, a note when a movie project uses them, Delete, Cancel.
struct DeleteConfirmationSheet: View {
    let count: Int
    /// Only for one moment: its words name what goes.
    let parts: MomentParts?
    let movieDrafts: Int
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if count == 1 {
                    Text("Delete this moment?", bundle: .module)
                } else {
                    Text("Delete these \(count) moments?", bundle: .module)
                }
            }
            .textStyle(.largeSheetTitle)
            .foregroundStyle(ColorToken.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
            Group {
                if count == 1, let parts {
                    parts.deletionMessage
                } else {
                    Text("They move to Recently deleted with their notes and voice notes. You can bring them back within 30 days.", bundle: .module)
                }
            }
            .textStyle(.sheetBody)
            .foregroundStyle(ColorToken.textBody.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
            if movieDrafts > 0 {
                HStack(spacing: 10) {
                    Icon.glyphFilm.image.resizable().scaledToFit().frame(width: 18, height: 16).accessibilityHidden(true)
                    Group {
                        if count == 1 {
                            Text("Used in \(movieDrafts) movie projects. It will be skipped there.", bundle: .module)
                        } else {
                            Text("Used in \(movieDrafts) movie projects. They will be skipped there.", bundle: .module)
                        }
                    }
                    .textStyle(.rowCaption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(ColorToken.textPrimary.color)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(FieldBlob().fill(ColorToken.accentPeach.color))
                .padding(.top, 16)
            }
            Button {
                onDelete()
                dismiss()
            } label: {
                count == 1 ? Text("Delete moment", bundle: .module) : Text("Delete \(count) moments", bundle: .module)
            }
            .buttonStyle(.destructive)
            .padding(.top, 22)
            .accessibilityIdentifier("delete.confirm")
            Button { dismiss() } label: { Text("Cancel", bundle: .module) }
                .buttonStyle(.text)
                .padding(.top, 6)
                .accessibilityIdentifier("delete.cancel")
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 8)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .presentationBackground(ColorToken.surfaceSheet.color)
    }

    @State private var height: CGFloat = 340
}

/// One moment in Recently deleted.
struct DeletedItem: Equatable, Identifiable {
    var item: MemoryItem
    var deletedAt: Date
    var thumbnailPath: String?

    var id: UUID { item.id }
}

/// M16/M16b: moments waiting 30 days before they go, newest deletion first.
@MainActor
@Observable
final class RecentlyDeletedModel {
    private(set) var items: [DeletedItem] = []
    private(set) var images: [UUID: UIImage] = [:]
    let library: MediaLibrary
    private let clock: any DateProvider

    init(library: MediaLibrary, clock: any DateProvider = SystemDateProvider()) {
        self.library = library
        self.clock = clock
    }

    var now: Date { clock.now() }
    var store: DeletionStore { DeletionStore(context: library.context, store: library.store, now: { [clock] in clock.now() }) }

    /// Past its 30 days a moment isn't shown any more, though the purge may not have run yet.
    func refresh() {
        let descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.deletedAt != nil && !$0.isInVault }, sortBy: [SortDescriptor(\.deletedAt, order: .reverse)])
        let now = now
        let locks = MomentLocks(context: library.context)
        items = ((try? library.context.fetch(descriptor)) ?? []).filter {
            $0.deletedAt.map { DeletionStore.expiry(deletedAt: $0) > now } ?? false
        }.map {
            DeletedItem(
                item: MemoryItem($0, locks: locks),
                deletedAt: $0.deletedAt ?? .now,
                thumbnailPath: $0.media.first { $0.role == .thumbnail }?.relativePath
            )
        }
    }

    func load(_ item: DeletedItem, pixels: Int = MemoriesModel.tilePixels) async {
        guard images[item.id] == nil, let path = item.thumbnailPath, let url = try? library.store.url(for: path),
              let image = try? await library.thumbnails.thumbnail(for: url, maxPixelSize: pixels) else { return }
        images[item.id] = UIImage(cgImage: image)
    }

    func daysLeft(_ item: DeletedItem) -> Int { DeletionStore.daysLeft(deletedAt: item.deletedAt, now: now) }

    /// N2: the pictures of moments that got a camera back, being made again.
    private(set) var pictures: Task<Void, Never>?

    /// The ones recovered: not what went past its 30 days meanwhile. Nil when saving failed and nothing changed.
    @discardableResult
    func recover(_ ids: Set<UUID>) -> Set<UUID>? {
        // N2: a deleted camera goes back into its moment when it can.
        let split = CameraSplit(library: library, now: { [clock] in clock.now() })
        let list = Array(ids)
        let parts = (try? library.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { list.contains($0.id) && $0.splitFromMomentID != nil }))) ?? []
        var back: Set<UUID> = []
        var failed: Set<UUID> = []
        var whole: [Moment] = []
        for part in parts {
            // Read before: a part put back is deleted.
            let id = part.id
            do {
                if let moment = try split.putBack(part) {
                    back.insert(id)
                    whole.append(moment)
                }
            } catch {
                // Not saved: it stays here, linked, for the next Recover.
                failed.insert(id)
            }
        }
        if !whole.isEmpty {
            let previous = pictures
            pictures = Task {
                await previous?.value
                await split.refreshPictures(whole)
            }
        }
        guard let rest = try? store.recover(ids.subtracting(back).subtracting(failed)) else { return back.isEmpty ? nil : back }
        return rest.union(back)
    }

    /// The next moment here whose 30 days run out.
    var nextExpiry: Date? { items.map { DeletionStore.expiry(deletedAt: $0.deletedAt) }.min() }
    func deleteForever(_ ids: Set<UUID>) { try? store.deleteForever(ids) }
}

struct RecentlyDeletedScreen: View {
    @Environment(\.mediaLibrary) private var library
    @Environment(AppLock.self) private var lock: AppLock?
    /// S05: with App Lock on, Recently deleted asks for Face ID every time it opens.
    @State private var unlocked = false

    var body: some View {
        if let library {
            if let lock, lock.isEnabled, !unlocked {
                AppLockView(biometry: lock.biometry) { Task { await ask(lock) } }
                    .task { await ask(lock) }
            } else {
                ModelHost({ RecentlyDeletedModel(library: library) }) { RecentlyDeletedHost(model: $0) }
            }
        }
    }

    private func ask(_ lock: AppLock) async {
        unlocked = await lock.confirm(String(appLocalized: "Open Recently deleted", bundle: .module, comment: "Why Face ID is asked for: to open Recently deleted"))
    }
}

private struct RecentlyDeletedHost: View {
    @State var model: RecentlyDeletedModel
    var body: some View { RecentlyDeletedView(model: model) }
}

/// M16: the grid with days left on each tile; Delete all and Recover all at the bottom - or, after Select, Delete
/// and Recover for the ticked ones.
struct RecentlyDeletedView: View {
    let model: RecentlyDeletedModel
    /// The moments ticked while selecting; nil when not selecting.
    @State private var selection: Set<UUID>?
    /// What Delete would remove for good, while its confirmation is up.
    @State private var deleting: Set<UUID>?

    init(model: RecentlyDeletedModel, selection: Set<UUID>? = nil) {
        self.model = model
        _selection = State(initialValue: selection)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Recently deleted", bundle: .module)
                    .textStyle(.displayTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                Text("Moments are deleted for good after 30 days. They are not shown anywhere else in the app.", bundle: .module)
                    .textStyle(.pageIntro)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    // M16's text box is 350 wide.
                    .padding(.leading, 20)
                    .padding(.trailing, 32)
                    .padding(.top, 6)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 4)], spacing: 4) {
                    ForEach(model.items) { item in
                        let tile = MemoryTile(item: item.item, detail: nil, image: model.images[item.id])
                            .overlay(alignment: .bottomLeading) { DaysLeftBadge(days: model.daysLeft(item)).padding(7) }
                        Group {
                            if selection != nil {
                                SelectableTile(selection: $selection, id: item.id, shape: StripTile.shape(item.item.capturedAt)) { tile }
                            } else {
                                NavigationLink(value: MemoriesRoute.deletedMoment(item.id)) { tile }
                                    .buttonStyle(.plain)
                            }
                        }
                        .accessibilityIdentifier("deleted.tile")
                        .task { await model.load(item) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
            }
            .padding(.bottom, 24)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            if selection != nil { SelectBar(selection: $selection, all: model.items.map(\.id)).clearOfBareTopEdge() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.items.isEmpty { actions }
        }
        .navigationTitle(Text("Recently deleted", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(selection == nil ? .automatic : .hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if !model.items.isEmpty, selection == nil {
                ToolbarItem(placement: .topBarTrailing) { SelectButton(selection: $selection, id: "deleted.select") }
            }
        }
        .task { model.refresh() }
        // Left open: a moment leaves the grid as its 30 days run out.
        .task(id: model.nextExpiry) {
            guard let next = model.nextExpiry else { return }
            try? await Task.sleep(for: .seconds(max(next.timeIntervalSince(model.now), 0) + 1))
            if !Task.isCancelled { model.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in model.refresh() }
        .confirmationDialog(
            Text("Delete \(deleting?.count ?? 0) moments for good?", bundle: .module),
            isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                model.deleteForever(deleting ?? [])
                selection = nil
            } label: {
                selection == nil ? Text("Delete all", bundle: .module) : Text("Delete", bundle: .module)
            }
        } message: {
            Text("This can't be undone.", bundle: .module)
        }
    }

    /// Delete all and Recover all; while selecting, Delete and Recover for the ticked ones.
    private var actions: some View {
        SelectActionsBar(isEnabled: selection?.isEmpty != true, inset: 20) {
            let chosen = selection ?? Set(model.items.map(\.id))
            Button { deleting = chosen } label: {
                (selection == nil ? Text("Delete all", bundle: .module) : Text("Delete", bundle: .module))
                    .textStyle(.rowTitle).foregroundStyle(ColorToken.textLink.color)
            }
            .accessibilityIdentifier(selection == nil ? "deleted.deleteAll" : "deleted.deleteSelected")
            Spacer()
            Button {
                model.recover(chosen)
                selection = nil
            } label: {
                (selection == nil ? Text("Recover all", bundle: .module) : Text("Recover", bundle: .module))
                    .textStyle(.rowTitle).foregroundStyle(ColorToken.textPrimary.color)
            }
            .accessibilityIdentifier(selection == nil ? "deleted.recoverAll" : "deleted.recoverSelected")
        }
    }
}

/// "⏱ 12 days" on a dark pill.
struct DaysLeftBadge: View {
    let days: Int

    var body: some View {
        HStack(spacing: 4) {
            Icon.glyphClock.image.resizable().frame(width: 12, height: 12)
            Text("\(days) days", bundle: .module).textStyle(.tileBadge)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(ColorToken.mediaScrim.color))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Removed in \(days) days", bundle: .module))
    }
}

struct DeletedMomentScreen: View {
    let id: UUID
    @Environment(\.mediaLibrary) private var library
    var body: some View {
        if let library { ModelHost({ RecentlyDeletedModel(library: library) }) { DeletedMomentHost(model: $0, id: id) } }
    }
}

private struct DeletedMomentHost: View {
    @State var model: RecentlyDeletedModel
    let id: UUID
    var body: some View { DeletedMomentView(model: model, id: id) }
}

/// M16b: the moment, how long ago it was deleted and how long it stays, Recover or Delete now.
struct DeletedMomentView: View {
    let model: RecentlyDeletedModel
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDelete = false
    /// Recover came too late: its 30 days were up.
    @State private var expired = false
    @Environment(\.locksOpen) private var locksOpen

    /// A written moment shows its paper, as everywhere else.
    @ViewBuilder
    private func face(_ item: MemoryItem) -> some View {
        if item.isLocked, !locksOpen {
            LockedCover(discSize: 64)
        } else if item.mediaType == .text {
            PaperTileFace(face: item.paperFace, glyphSize: 20, isLarge: true)
        } else if let image = model.images[id] {
            Image(uiImage: image).filling()
        }
    }

    var body: some View {
        ScrollView {
            if let item = model.items.first(where: { $0.id == id }) {
                VStack(spacing: 0) {
                    Color(hex: 0x9C8573)
                        .overlay { face(item.item) }
                        .aspectRatio(386 / 440, contentMode: .fit)
                        .clipShape(ViewerPhotoBlob())
                        .overlay(alignment: .bottomLeading) { DaysLeftBadge(days: model.daysLeft(item)).padding(16) }
                        .accessibilityElement()
                        .accessibilityLabel(MemoryTile.kind(item.item.mediaType, face: item.item.paperFace))
                        .padding(.horizontal, 8)
                        .task { await model.load(item, pixels: MomentViewerModel.photoPixels) }
                    // `Card / Deleted info`: 370x64, the clock centred 14 pt in, lines 18 pt apart.
                    HStack(spacing: 10) {
                        Icon.glyphClock.image.resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            let ago = DeletionStore.daysAgo(deletedAt: item.deletedAt, now: model.now)
                            ago == 0 ? Text("Deleted today.", bundle: .module) : Text("Deleted \(ago) days ago.", bundle: .module)
                            Text("Will be removed in \(model.daysLeft(item)) days.", bundle: .module)
                        }
                        .textStyle(.infoCard)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(minHeight: 64)
                    .background(FieldBlob().fill(ColorToken.surfaceCard.color))
                    .accessibilityElement(children: .combine)
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    Button {
                        // Not saved (a full disk): it stays here, as it is.
                        guard let recovered = model.recover([id]) else { return }
                        if recovered.contains(id) { dismiss() } else { expired = true }
                    } label: { Text("Recover", bundle: .module) }
                    .buttonStyle(.primary)
                    .padding(.horizontal, 20)
                    .padding(.top, 28)
                    .accessibilityIdentifier("deleted.recover")
                    Button { confirmsDelete = true } label: { Text("Delete now", bundle: .module) }
                        .buttonStyle(.text)
                        .padding(.top, 8)
                        .accessibilityIdentifier("deleted.deleteNow")
                }
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task {
            model.refresh()
            // Gone meanwhile: past its 30 days, purged or recovered elsewhere.
            if !model.items.contains(where: { $0.id == id }) { dismiss() }
        }
        // Left open: it closes itself once its 30 days are up (Andrew, 2026-11-20).
        .task(id: model.items.first(where: { $0.id == id })?.deletedAt) {
            guard let deletedAt = model.items.first(where: { $0.id == id })?.deletedAt else { return }
            let left = DeletionStore.expiry(deletedAt: deletedAt).timeIntervalSince(model.now)
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            guard !Task.isCancelled, !expired else { return }
            dismiss()
        }
        .alert(Text("Its 30 days are up: this moment is already deleted.", bundle: .module, comment: "Recently deleted (M16b): Recover tapped after the moment's 30 days ran out"), isPresented: $expired) {
            Button { dismiss() } label: { Text("OK", bundle: .module) }
        }
        .confirmationDialog(Text("Delete this moment for good?", bundle: .module), isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button(role: .destructive) {
                model.deleteForever([id])
                dismiss()
            } label: { Text("Delete now", bundle: .module) }
        } message: {
            Text("This can't be undone.", bundle: .module)
        }
    }
}
