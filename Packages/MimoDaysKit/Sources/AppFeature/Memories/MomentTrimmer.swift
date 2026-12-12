@preconcurrency import AVFoundation
import Core
import Foundation
import os
import Persistence
import SwiftData

/// N13 (§X8): a saved video moment's ends. Remembered, the files stay whole and Trim brings any second back; cut,
/// the files keep only their seconds and what was timed by the video moves with them (its pieces, its slow part,
/// its clips' trims in movies).
@MainActor
struct MomentTrimmer {
    let library: MediaLibrary
    var now: () -> Date = Date.init

    nonisolated private static let logger = Logger(subsystem: "MimoDays", category: "MomentTrimmer")

    enum TrimError: Error { case notAVideo, exportFailed }

    /// Trim's Done: remembered, or cut into the files; a failure is logged and leaves the moment as it was.
    func apply(_ trim: TrimModel, cut: Bool, to moment: Moment) async {
        do {
            if cut {
                try await self.cut(moment, to: trim.edits(moment.edits))
            } else {
                try await remember(trim.edits(moment.edits), on: moment)
            }
        } catch {
            Self.logger.error("Trimming failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Keep the whole video on: only the ends change.
    func remember(_ edits: MomentEdits, on moment: Moment) async throws {
        moment.edits = edits
        moment.modifiedAt = now()
        try save()
        await MomentPictures(library: library).refresh(ViewerMoment(moment))
    }

    /// Keep the whole video off: the files are cut to `edits`' ends, which are then cleared. Both cameras are cut
    /// into temporary files first; the moment changes only once both are there, in one save. A selfie with nothing
    /// left in the kept seconds goes with them.
    func cut(_ moment: Moment, to edits: MomentEdits) async throws {
        guard moment.mediaType == .video, let main = Self.main(of: moment) else { throw TrimError.notAVideo }
        let selfie = moment.media.first { ($0.role == .rearSource || $0.role == .frontSource) && $0.id != main.id }
        let mainURL = try library.store.url(for: main.relativePath)
        let duration = try await AVURLAsset(url: mainURL).load(.duration).seconds
        let mainSpan = EditTimeline(edits: MomentEdits(trim: edits.trim), duration: duration).kept
        let shift = mainSpan.start
        let length = mainSpan.duration

        var temporary: [URL] = []
        defer { for url in temporary { try? FileManager.default.removeItem(at: url) } }
        let cutMain = try await Self.cut(mainURL, from: mainSpan.start, to: mainSpan.end)
        temporary.append(cutMain.url)
        var cutSelfie: (url: URL, duration: Double, offset: Double)?
        var dropsSelfie = false
        if let selfie {
            let offset = selfie.startOffset ?? 0
            let span = edits.selfieSpan ?? mainSpan
            let selfieURL = try library.store.url(for: selfie.relativePath)
            let selfieLength = try await AVURLAsset(url: selfieURL).load(.duration).seconds
            // In the selfie file's own seconds; it covers the main video's `offset...offset + length`.
            let from = max(span.start, mainSpan.start, offset) - offset
            let to = min(span.end, mainSpan.end, offset + selfieLength) - offset
            if to - from >= 0.1 {
                let cut = try await Self.cut(selfieURL, from: from, to: to)
                temporary.append(cut.url)
                cutSelfie = (cut.url, cut.duration, from + offset - shift)
            } else {
                dropsSelfie = true
            }
        }

        var written: [String] = []
        let storedMain: StoredFile
        var storedSelfie: StoredFile?
        do {
            storedMain = try library.store.store(moving: cutMain.url, in: .originals)
            written.append(storedMain.relativePath)
            if let cutSelfie {
                storedSelfie = try library.store.store(moving: cutSelfie.url, in: .originals)
                written.append(storedSelfie!.relativePath)
            }
        } catch {
            for path in written { try? library.store.remove(path) }
            throw error
        }

        // From here to the save nothing waits: no other change lands in between.
        var stale = [main.relativePath]
        main.relativePath = storedMain.relativePath
        main.checksum = storedMain.checksum
        main.byteCount = storedMain.byteCount
        main.duration = cutMain.duration
        var cutIDs: Set<UUID> = [main.id]
        if let selfie, let storedSelfie, let cutSelfie {
            stale.append(selfie.relativePath)
            selfie.relativePath = storedSelfie.relativePath
            selfie.checksum = storedSelfie.checksum
            selfie.byteCount = storedSelfie.byteCount
            selfie.duration = cutSelfie.duration
            selfie.startOffset = cutSelfie.offset
            cutIDs.insert(selfie.id)
        } else if let selfie, dropsSelfie {
            stale.append(selfie.relativePath)
            cutIDs.insert(selfie.id)
            moment.media.removeAll { $0.id == selfie.id }
            library.context.delete(selfie)
            moment.pipLayout = nil
        }
        moment.pieces = moment.pieces.compactMap { piece in
            var piece = piece
            let end = min(piece.end - shift, length)
            piece.start = max(piece.start - shift, 0)
            guard end - piece.start > 0.05 else { return nil }
            piece.duration = end - piece.start
            return piece
        }
        var left = edits
        left.trim = nil
        left.selfieTrim = nil
        // A selfie cut to its own ends shows only those, as it did.
        if edits.selfieTrim != nil, let cutSelfie {
            let own = TimeSpan(start: max(cutSelfie.offset, 0), end: min(cutSelfie.offset + cutSelfie.duration, length))
            if own.duration > 0.1, own != TimeSpan(start: 0, end: length) { left.selfieTrim = own }
        }
        // The slow part, chosen or the middle half, stays where it was in the picture.
        left.slowPart = edits.slowSpan(duration: duration).flatMap { slow in
            let span = TimeSpan(start: max(slow.start - shift, 0), end: min(slow.end - shift, length))
            return span.duration > 0.1 ? span : nil
        }
        // Cut away whole, it doesn't come back as the middle half of what's left: the video plays at its speed.
        if edits.isSlowMotion, left.slowPart == nil {
            left.frameRate = nil
            left.slowTimes = nil
        }
        moment.edits = left
        for clip in moment.movieClips {
            let oldStart = clip.trimStart ?? 0
            if let start = clip.trimStart { clip.trimStart = max(start - shift, 0) }
            if let end = clip.trimEnd {
                let start = clip.trimStart ?? 0
                // A clip whose seconds were all cut away keeps its length from the new start (a day's second stays one).
                let kept = end - shift - start
                clip.trimEnd = min(kept >= 0.1 ? end - shift : start + max(end - oldStart, 0.1), length)
            }
        }
        // Pieces placed on the camera ride with the moment in movies too, timed from its video's start.
        let momentID = moment.id
        let riding = (try? library.context.fetch(FetchDescriptor<MovieOverlay>(predicate: #Predicate { $0.momentID == momentID }))) ?? []
        for overlay in riding {
            let end = min(overlay.start + overlay.duration - shift, length)
            overlay.start = max(overlay.start - shift, 0)
            if end - overlay.start > 0.05 {
                overlay.duration = end - overlay.start
            } else {
                library.context.delete(overlay)
            }
        }
        // The pictures made of the whole video go with it.
        let composites = moment.media.filter { $0.role == .composedPreview || $0.role == .thumbnail }
        stale += composites.map(\.relativePath)
        moment.media.removeAll { media in composites.contains { $0 === media } }
        for media in composites { library.context.delete(media) }
        // N2: a camera deleted from it no longer fits the cut video: put back, it comes as a moment of its own.
        let id = moment.id
        for part in (try? library.context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { $0.splitFromMomentID == id }))) ?? [] {
            part.splitFromMomentID = nil
            part.splitLayout = nil
        }
        moment.modifiedAt = now()
        do {
            try save()
        } catch {
            for path in written { try? library.store.remove(path) }
            throw error
        }
        for path in stale {
            try? library.store.remove(path)
            try? library.store.remove(LoopPreviews.path(for: path))
        }
        // A whole original moved to the person's folder can't come back over the cut: it stays there as their file.
        if let archive = library.archive, cutIDs.contains(where: { archive.isMoved(mediaID: $0) }) {
            try? await archive.forget(cutIDs, in: try? archive.folder())
        }
        await MomentPictures(library: library).refresh(ViewerMoment(moment))
    }

    /// The video's main camera: the one that isn't in the window.
    static func main(of moment: Moment) -> MomentMedia? {
        if let cameras = CameraSplit.cameras(of: moment) { return cameras.main }
        return moment.media.first { $0.role == .rearSource || $0.role == .frontSource }
    }

    /// `from...to` seconds of the file's video, to a new temporary file of the same kind; nothing re-encoded.
    nonisolated static func cut(_ url: URL, from: Double, to: Double) async throws -> (url: URL, duration: Double) {
        let asset = AVURLAsset(url: url)
        var start = CMTime.zero
        if let track = try await asset.loadTracks(withMediaType: .video).first { start = try await VideoComposer.mediaRange(of: track).start }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { throw TrimError.exportFailed }
        session.timeRange = CMTimeRange(
            start: CMTimeAdd(start, CMTime(seconds: from, preferredTimescale: 600)), duration: CMTime(seconds: to - from, preferredTimescale: 600)
        )
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension.lowercased()
        let output = FileManager.default.temporaryDirectory.appending(path: "trim-\(UUID().uuidString).\(ext)")
        do {
            try await session.export(to: output, as: ext == "mp4" ? .mp4 : .mov)
        } catch {
            logger.error("Cutting a video failed: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: output)
            throw TrimError.exportFailed
        }
        do {
            return (output, try await AVURLAsset(url: output).load(.duration).seconds)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private func save() throws {
        do {
            try library.context.save()
        } catch {
            library.context.rollback()
            throw error
        }
    }
}
