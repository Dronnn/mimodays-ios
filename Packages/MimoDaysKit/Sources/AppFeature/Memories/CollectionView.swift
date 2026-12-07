import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI

struct CollectionScreen: View {
    let id: UUID
    @Environment(\.mediaLibrary) private var library

    var body: some View {
        if let library { ModelHost({ CollectionModel(id: id, library: library) }) { CollectionHost(model: $0) } }
    }
}

private struct CollectionHost: View {
    @State var model: CollectionModel
    var body: some View { CollectionView(model: model) }
}

/// M12: the cover, the name, how many moments and when, Add moments, then its moments oldest first.
/// ••• renames or deletes it; a long press takes one moment out. Make a movie starts the wizard with this collection.
struct CollectionView: View {
    let model: CollectionModel
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router
    @State private var adds = false
    @State private var renames = false
    @State private var newTitle = ""
    @State private var confirmsDelete = false
    @Environment(\.locksOpen) private var locksOpen
    @Environment(PatternLock.self) private var pattern: PatternLock?

    var body: some View {
        // N31 CL03: a locked collection opens with the pattern (or Face ID), as a locked moment does.
        if model.isLocked && !locksOpen {
            LockedMomentPage(title: Text(model.title))
                .background(ColorToken.canvas.color.ignoresSafeArea())
                .task { model.refresh() }
                .onChange(of: model.exists) { if !model.exists { dismiss() } }
        } else {
            content
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color(hex: 0x9C8573)
                    .overlay { if let cover = model.cover { Image(uiImage: cover).filling() } }
                    .frame(height: 190)
                    .clipShape(DayCardBlob())
                    .padding(.horizontal, 16)
                    .accessibilityHidden(true)
                Text(model.title)
                    .textStyle(.displayTitle)
                    .foregroundStyle(ColorToken.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                subtitle
                    .textStyle(.rowCaption)
                    .foregroundStyle(ColorToken.textSecondary.color)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                // `Button / Half`: Add moments and Make a movie side by side; stacked when they don't fit.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions }
                    VStack(spacing: 8) { actions }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 4)], spacing: 4) {
                    ForEach(model.items) { item in
                        MomentTileLink(MemoriesRoute.moment(MomentPager(ids: model.items.map(\.id), start: item.id, origin: .collection(model.title)))) {
                            MemoryTile(item: item, detail: model.details[item.id], image: model.image(item.id))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { model.remove(item.id) } label: {
                                Label { Text("Remove from collection", bundle: .module) } icon: { Icon.glyphClose.image }
                            }
                        }
                        .task(id: model.details[item.id]?.thumbnailPath) { await model.load(item.id) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .padding(.bottom, 24)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .background(ColorToken.canvas.color.ignoresSafeArea())
        .navigationTitle(Text(model.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        newTitle = model.title
                        renames = true
                    } label: { Text("Rename", bundle: .module) }
                    // N31 CL02: with a pattern set, the whole collection locks, or goes to the vault.
                    if pattern?.isSet == true {
                        Button { model.setLocked(!model.isLocked) } label: {
                            Label {
                                model.isLocked
                                    ? Text("Unlock this collection", bundle: .module, comment: "N31: collection ••• menu, opens a locked collection for good")
                                    : Text("Lock this collection", bundle: .module, comment: "N31: collection ••• menu, its moments are covered everywhere and left off the map")
                            } icon: { Icon.glyphLock.image }
                        }
                        .accessibilityIdentifier("collection.lock")
                        Button(action: model.moveToVault) {
                            Label { Text("Move to the vault", bundle: .module) } icon: { Icon.glyphArchive.image }
                        }
                        .accessibilityIdentifier("collection.vault")
                    }
                    Button(role: .destructive) { confirmsDelete = true } label: { Text("Delete collection", bundle: .module) }
                } label: {
                    Icon.glyphMore.image.foregroundStyle(ColorToken.textPrimary.color)
                }
                .accessibilityLabel(Text("More", bundle: .module))
                .accessibilityIdentifier("collection.more")
            }
        }
        .task {
            model.refresh()
            await model.loadCover()
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            model.refresh()
            Task { await model.loadCover() }
        }
        .onChange(of: model.exists) { if !model.exists { dismiss() } }
        .sheet(isPresented: $adds) {
            AddMomentsSheet(library: model.library, excluded: Set(model.items.map(\.id))) { model.add($0) }
        }
        .alert(Text("Rename collection", bundle: .module), isPresented: $renames) {
            TextField(text: $newTitle) { Text("Name", bundle: .module) }
            Button { model.rename(newTitle) } label: { Text("Save", bundle: .module) }
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
        }
        .confirmationDialog(
            Text("Delete “\(model.title)”?", bundle: .module), isPresented: $confirmsDelete, titleVisibility: .visible
        ) {
            Button(role: .destructive) { model.delete() } label: { Text("Delete collection", bundle: .module) }
        } message: {
            Text("Its moments stay in Memories.", bundle: .module)
        }
    }

    /// "24 moments · Mar – Nov 2026".
    @ViewBuilder private var actions: some View {
        Button { adds = true } label: {
            Label { Text("Add moments", bundle: .module) } icon: { Icon.glyphPlus.image.resizable().frame(width: 18, height: 18) }
        }
        .buttonStyle(SoftButtonStyle())
        .accessibilityIdentifier("collection.add")
        Button { router.open(.newMovie(MovieSourceRule(kind: .collection, collectionID: model.id))) } label: {
            Label { Text("Make a movie", bundle: .module) } icon: { Icon.glyphFilm.image.resizable().frame(width: 20, height: 20) }
        }
        .buttonStyle(SoftButtonStyle())
        .accessibilityIdentifier("collection.movie")
    }

    private var subtitle: Text {
        let count = Text("\(model.items.count) moments", bundle: .module)
        guard let span = model.span else { return count }
        let first = MemoriesView.dayDate(span.first)
        let last = MemoriesView.dayDate(span.last)
        let months = span.first / 100 == span.last / 100
            ? Text(first, format: Date.FormatStyle(timeZone: .gmt).month(.abbreviated).year())
            : Text(first..<last, format: Date.IntervalFormatStyle(timeZone: .gmt).month(.abbreviated).year())
        return Text("Collection detail: \(count) · \(months)", bundle: .module)
    }
}

/// Every moment not in the collection yet, newest first; tap to choose, then Add.
struct AddMomentsSheet: View {
    let library: MediaLibrary
    let excluded: Set<UUID>
    let onAdd: ([UUID]) -> Void
    @State private var items: [MemoryItem] = []
    @State private var images: [UUID: UIImage] = [:]
    @State private var chosen: [UUID] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 4)], spacing: 4) {
                    ForEach(items) { item in
                        Button { toggle(item.id) } label: {
                            MemoryTile(item: item, detail: nil, image: images[item.id], leavesRoomForMark: true)
                                .overlay { SelectionMark(isOn: chosen.contains(item.id), shape: StripTile.shape(item.capturedAt)) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen.contains(item.id) ? .isSelected : [])
                        .task { await load(item.id) }
                    }
                }
                .padding(16)
            }
            .background(ColorToken.surfaceSheet.color.ignoresSafeArea())
            .navigationTitle(Text("Add moments", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Cancel", bundle: .module) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onAdd(chosen)
                        dismiss()
                    } label: { Text("Add", bundle: .module) }
                    .disabled(chosen.isEmpty)
                    .accessibilityIdentifier("addMoments.add")
                }
            }
        }
        .tint(ColorToken.textLink.color)
        .task { fetch() }
    }

    private func toggle(_ id: UUID) {
        if let index = chosen.firstIndex(of: id) { chosen.remove(at: index) } else { chosen.append(id) }
    }

    private func fetch() {
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.deletedAt == nil && !$0.isInVault }, sortBy: [SortDescriptor(\.capturedAt, order: .reverse)])
        descriptor.propertiesToFetch = [\.id, \.localDay, \.capturedAt, \.timeZoneID, \.mediaTypeRaw, \.originRaw, \.isFavorite, \.isLocked]
        let locks = MomentLocks(context: library.context)
        items = ((try? library.context.fetch(descriptor)) ?? []).filter { !excluded.contains($0.id) }.map {
            MemoryItem($0, locks: locks)
        }
    }

    private func load(_ id: UUID) async {
        guard images[id] == nil else { return }
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let path = (try? library.context.fetch(descriptor).first)?.media.first(where: { $0.role == .thumbnail })?.relativePath,
              let url = try? library.store.url(for: path),
              let image = try? await library.thumbnails.thumbnail(for: url, maxPixelSize: MemoriesModel.tilePixels) else { return }
        images[id] = UIImage(cgImage: image)
    }
}
