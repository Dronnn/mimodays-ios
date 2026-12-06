import Core
import Foundation
import Persistence
import SwiftData

/// N2 (Penpot §X4): a moment taken with both cameras keeps one. The other waits 30 days in Recently deleted as a
/// moment of its own, which remembers where it came from: Restore puts it back there while that moment still has one
/// camera, or keeps it as a moment on its own. The one left takes the screen.
@MainActor
struct CameraSplit {
    let library: MediaLibrary
    var now: () -> Date = Date.init

    enum Camera: Equatable { case main, selfie }

    /// The main camera and the selfie as the card shows them; nil unless the moment shows both.
    static func cameras(of moment: Moment) -> (main: MomentMedia, selfie: MomentMedia)? {
        guard let window = moment.pipLayout?.source else { return nil }
        let sources = moment.media.filter { $0.role == .rearSource || $0.role == .frontSource }
        guard let selfie = sources.first(where: { $0.role == window }), let main = sources.first(where: { $0.role != window }) else { return nil }
        return (main, selfie)
    }

    /// Whether the card offers "Keep one camera…": both cameras, out of Recently deleted and the vault.
    static func canSplit(_ moment: Moment) -> Bool {
        moment.deletedAt == nil && !moment.isInVault && cameras(of: moment) != nil
    }

    /// Deletes `camera` from the moment: it goes to Recently deleted as a moment of its own. The new moment's id.
    @discardableResult
    func delete(_ camera: Camera, of moment: Moment) async throws -> UUID {
        guard Self.canSplit(moment), let cameras = Self.cameras(of: moment) else { throw SplitError.notTwoCameras }
        let gone = camera == .main ? cameras.main : cameras.selfie
        let date = now()
        let part = Moment(captured: moment.captureTime, origin: moment.origin, mediaType: moment.mediaType, createdAt: date)
        part.captureFormat = moment.captureFormat
        part.deletedAt = date
        part.splitFromMomentID = moment.id
        part.splitLayout = moment.pipLayout
        // Covered and kept out of memories as the moment was, its day's or collection's lock included.
        part.isLocked = MomentLocks(context: library.context).isLocked(moment)
        part.isHiddenFromMemories = moment.isHiddenFromMemories
        library.context.insert(part)
        moment.media.removeAll { $0.id == gone.id }
        part.media.append(gone)
        // The pictures made of both go in the same save: nothing shows or shares the deleted camera even if the
        // new ones are never made.
        let composites = moment.media.filter { $0.role == .composedPreview || $0.role == .thumbnail }
        let stale = composites.map(\.relativePath)
        moment.media.removeAll { media in composites.contains { $0 === media } }
        for media in composites { library.context.delete(media) }
        moment.pipLayout = nil
        moment.modifiedAt = date
        try save()
        for path in stale { try? library.store.remove(path) }
        await MomentPictures(library: library).refresh(ViewerMoment(moment))
        await MomentPictures(library: library).refresh(ViewerMoment(part))
        return part.id
    }

    /// Puts a deleted camera back into its moment when that one is here with one camera, within its 30 days; true if
    /// it did (the part is gone, the moment has both again). Otherwise the part stays a moment of its own
    /// (`DeletionStore.recover` brings it out of Recently deleted). The moment's pictures are made again by the caller
    /// (`refreshPictures`), after.
    @discardableResult
    func putBack(_ part: Moment) throws -> Moment? {
        guard let fromID = part.splitFromMomentID, let layout = part.splitLayout, let deletedAt = part.deletedAt,
              DeletionStore.expiry(deletedAt: deletedAt) > now(),
              let source = part.media.first(where: { $0.role == .rearSource || $0.role == .frontSource }) else { return nil }
        var descriptor = FetchDescriptor<Moment>(predicate: #Predicate { $0.id == fromID })
        descriptor.fetchLimit = 1
        let other: MediaRole = source.role == .rearSource ? .frontSource : .rearSource
        guard let moment = try library.context.fetch(descriptor).first, moment.deletedAt == nil, !moment.isInVault,
              moment.mediaType == part.mediaType,
              moment.media.filter({ $0.role == .rearSource || $0.role == .frontSource }).map(\.role) == [other]
        else { return nil }
        let leftovers = part.media.filter { $0.id != source.id }.map(\.relativePath)
        part.media.removeAll { $0.id == source.id }
        moment.media.append(source)
        moment.pipLayout = layout
        moment.modifiedAt = now()
        library.context.delete(part)
        try save()
        for path in leftovers { try? library.store.remove(path) }
        return moment
    }

    /// The pictures of moments that got a camera back, one after another.
    func refreshPictures(_ moments: [Moment]) async {
        for moment in moments { await MomentPictures(library: library).refresh(ViewerMoment(moment)) }
    }

    enum SplitError: Error { case notTwoCameras }

    private func save() throws {
        do {
            try library.context.save()
        } catch {
            library.context.rollback()
            throw error
        }
    }
}
