import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI

/// Touch and hold on any tile, every kind (Andrew, 2026-12-05): Open, Share, Favorite, Add to collection, Hide from
/// memories, Lock this moment and Move to the vault (with a pattern), Delete. Covered tiles never get here.
struct TileMenu: ViewModifier {
    let id: UUID
    let isVideo: Bool
    let still: UIImage?
    let library: MediaLibrary
    let open: TileOpen?

    /// What the menu opened, one at a time.
    enum Action: Identifiable {
        case share(MomentExportModel)
        case collect
        case delete(MomentParts, movieDrafts: Int)

        var id: String {
            switch self {
            case .share: "share"
            case .collect: "collect"
            case .delete: "delete"
            }
        }
    }

    @State private var action: Action?
    @State private var collections: Set<UUID> = []
    /// The moment whose collections the picker is choosing: the tile may show another one by the time it closes.
    @State private var collecting: UUID?
    @State private var deletesFromVault = false
    @Environment(MoviePreferences.self) private var moviePreferences: MoviePreferences?

    func body(content: Content) -> some View {
        Group {
            // B2: lifted from the tile's own outline, not from its square picture.
            if isVideo {
                // Lifted and playing without sound, as iOS previews do (Andrew, 2026-11-16).
                content
                    .contentShape(.contextMenuPreview, MemoryCardOutline())
                    .contextMenu { items } preview: { TilePreview(id: id, still: still, library: library) }
            } else {
                content
                    .contentShape(.contextMenuPreview, MemoryCardOutline())
                    .contextMenu { items }
            }
        }
        .sheet(item: $action, onDismiss: saveCollections) { action in
            switch action {
            case let .share(model): MomentExportSheet(model: model)
            case .collect: CollectionPickerSheet(library: library, selection: $collections)
            case let .delete(parts, drafts):
                DeleteConfirmationSheet(count: 1, parts: parts, movieDrafts: drafts) {
                    try? DeletionStore(context: library.context, store: library.store).moveToRecentlyDeleted([id])
                }
            }
        }
        // N27: from the vault, gone for good.
        .confirmationDialog(Text("Delete this moment?", bundle: .module), isPresented: $deletesFromVault, titleVisibility: .visible) {
            Button(role: .destructive) {
                try? MomentVault.deleteForever([id], in: library.context, store: library.store)
            } label: { Text("Delete", bundle: .module) }
        } message: {
            Text("It's gone for good: the vault keeps nothing in Recently deleted.", bundle: .module)
        }
    }

    private var items: some View {
        TileMenuItems(id: id, library: library, open: open) {
            action = .share(MomentExportModel(ids: [id], library: library, exactPlace: moviePreferences?.value.exactPlaceInFiles ?? false))
        } collect: {
            collections = (try? CollectionStore(context: library.context).collectionIDs(of: id)) ?? []
            collecting = id
            action = .collect
        } delete: { moment in
            if moment.isInVault {
                deletesFromVault = true
            } else {
                let drafts = (try? DeletionStore(context: library.context, store: library.store).movieDrafts(using: [id])) ?? 0
                action = .delete(MomentParts(moment), movieDrafts: drafts)
            }
        }
    }

    /// The picker's choice, once it closes.
    private func saveCollections() {
        guard let moment = collecting else { return }
        collecting = nil
        do {
            try CollectionStore(context: library.context).place(moment, in: collections)
            try library.context.save()
        } catch {
            library.context.rollback()
        }
    }
}

/// The menu's rows, read only when the menu opens: a tile's body never fetches for them.
private struct TileMenuItems: View {
    let id: UUID
    let library: MediaLibrary
    let open: TileOpen?
    let share: () -> Void
    let collect: () -> Void
    let delete: (Moment) -> Void
    @Environment(PatternLock.self) private var pattern: PatternLock?
    @Environment(\.locksOpen) private var locksOpen

    var body: some View {
        let label = Label { Text("Open", bundle: .module) } icon: { Icon.glyphChevron.image }
        switch open {
        case let .route(route): NavigationLink(value: route) { label }
        case let .action(action): Button(action: action) { label }
        case nil: EmptyView()
        }
        // Covered (a tile that keeps its menu under the cover): Open only, which asks for the pattern.
        if let moment = library.moment(id), locksOpen || !MomentLocks(context: library.context).isLocked(moment) {
            Button(action: share) {
                Label { Text("Share", bundle: .module) } icon: { Icon.glyphShare.image }
            }
            Button { library.toggleFavorite(id) } label: {
                Label { Text("Favorite", bundle: .module) } icon: { (moment.isFavorite ? Icon.glyphHeartFilled : .glyphHeart).image }
            }
            Button(action: collect) {
                Label { Text("Add to collection", bundle: .module) } icon: { Icon.glyphCollection.image }
            }
            let visibility = MemoryVisibility(context: library.context)
            // Hidden with its day: showing it again is the day's choice.
            if !visibility.isHiddenWithItsDay(moment) {
                Button { change { try MemoryVisibility.setHidden(!moment.isHiddenFromMemories, moment, in: library.context) } } label: {
                    Label {
                        moment.isHiddenFromMemories ? Text("Show in memories", bundle: .module) : Text("Hide from memories", bundle: .module)
                    } icon: { Icon.glyphArchive.image }
                }
            }
            if pattern?.isSet == true {
                // Locked with its day: unlocking it is the day's choice.
                if !MomentLocks(context: library.context).isLockedWithItsDay(moment) {
                    Button { change { try MomentLocks.setLocked(!moment.isLocked, moment, in: library.context) } } label: {
                        Label {
                            moment.isLocked ? Text("Unlock this moment", bundle: .module) : Text("Lock this moment", bundle: .module)
                        } icon: { Icon.glyphLock.image }
                    }
                }
                Button { change { try MomentVault.move([id], intoVault: !moment.isInVault, in: library.context) } } label: {
                    Label {
                        moment.isInVault ? Text("Move out of the vault", bundle: .module) : Text("Move to the vault", bundle: .module)
                    } icon: { VaultGlyph.image }
                }
            }
            Button(role: .destructive) { delete(moment) } label: {
                Label { Text("Delete", bundle: .module) } icon: { Icon.glyphTrash.image }
            }
        }
    }

    /// Saved at once; one that can't be is taken back.
    private func change(_ save: () throws -> Void) {
        do {
            try save()
        } catch {
            library.context.rollback()
        }
    }
}
