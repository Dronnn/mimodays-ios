import Core
import Foundation
import OSLog
import Persistence
import SwiftData

/// Movie projects and their rendered files. A project is the edit decisions (which moments, in what order,
/// shape, captions, sound); a render is one file made from it. Losing the file never loses the project.
@MainActor
struct MovieStore {
    let context: ModelContext
    let store: MediaStore
    var now: () -> Date = Date.init
    private let logger = Logger(subsystem: "MimoDays", category: "Movies")

    /// Projects not rendered yet, last edited first (F01's Drafts).
    func drafts() throws -> [MovieProject] {
        try projects().filter { $0.render == nil }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Rendered movies, newest render first (F01's Movies).
    func movies() throws -> [MovieProject] {
        try projects().filter { $0.render != nil }.sorted { ($0.render?.renderedAt ?? .distantPast) > ($1.render?.renderedAt ?? .distantPast) }
    }

    /// A new draft of these moments, in this order.
    @discardableResult
    func create(
        title: String, source: MovieSourceRule, length: MovieLength, aspectRatio: MovieAspectRatio, fit: MovieFit,
        momentIDs: [UUID], seed: Int = 0, defaults: MovieDefaults = MovieDefaults()
    ) throws -> MovieProject {
        let project = MovieProject(title: title, sourceRule: source, aspectRatio: aspectRatio, length: length, createdAt: now())
        project.fit = fit
        project.selectionSeed = seed
        // S06: dates, places and transitions start as set in Settings.
        project.showsDates = defaults.showsDates
        project.showsPlaces = defaults.showsPlaces
        context.insert(project)
        let moments = try self.moments(momentIDs)
        for (position, id) in momentIDs.enumerated() {
            guard let moment = moments[id] else { continue }
            let clip = MovieClip(project: project, moment: moment, position: position)
            clip.transition = defaults.transition
            context.insert(clip)
            Self.adoptPieces(of: moment, into: project, in: context)
        }
        try save()
        return project
    }

    /// P8.9: one clip a day in day order, each one second, cut to the next; the rule keeps the period and the picks.
    func createOneSecond(
        title: String, period: ClosedRange<Int>, days: [OneSecondPerDay.Day], aspectRatio: MovieAspectRatio, fit: MovieFit,
        defaults: MovieDefaults = MovieDefaults()
    ) throws -> MovieProject {
        let ids = days.sorted { $0.day < $1.day }.map(\.picked)
        let rule = MovieSourceRule(
            kind: .oneSecondPerDay, start: MemoriesView.dayDate(period.lowerBound), end: MemoriesView.dayDate(period.upperBound), momentIDs: ids
        )
        let project = try create(title: title, source: rule, length: .full, aspectRatio: aspectRatio, fit: fit, momentIDs: ids, defaults: defaults)
        for clip in project.orderedClips { Self.makeOneSecond(clip) }
        try save()
        return project
    }

    /// "Change moment" on a day: another moment of that day takes the clip's place, still one second.
    func changeMoment(of clip: MovieClip, to momentID: UUID) throws {
        guard let moment = try moments([momentID])[momentID], let project = clip.project else { return }
        let old = clip.moment?.id
        clip.moment = moment
        Self.makeOneSecond(clip)
        var rule = project.sourceRule
        rule.momentIDs = rule.momentIDs.map { $0 == old ? momentID : $0 }
        project.sourceRule = rule
        try save()
    }

    private static func makeOneSecond(_ clip: MovieClip) {
        clip.trimStart = 0
        clip.trimEnd = OneSecondPerDay.seconds
        // One second is too short for a fade.
        clip.transition = .cut
    }

    /// A new draft with the same moments and edits; the render stays with the original.
    @discardableResult
    func duplicate(_ project: MovieProject) throws -> MovieProject {
        let copy = MovieProject(
            title: String(appLocalized: "\(project.title) copy", bundle: .module, comment: "Title of a duplicated movie project"),
            sourceRule: project.sourceRule, aspectRatio: project.aspectRatio, length: project.length, createdAt: now()
        )
        copy.style = project.style
        copy.customLength = project.customLength
        copy.fit = project.fit
        copy.showsDates = project.showsDates
        copy.showsPlaces = project.showsPlaces
        copy.clipSoundLevel = project.clipSoundLevel
        copy.voiceNoteLevel = project.voiceNoteLevel
        copy.showsTitle = project.showsTitle
        copy.selectionSeed = project.selectionSeed
        copy.videoLook = project.videoLook
        context.insert(copy)
        for clip in project.orderedClips {
            guard let moment = clip.moment else { continue }
            let new = MovieClip(project: copy, moment: moment, position: clip.position)
            new.trimStart = clip.trimStart
            new.trimEnd = clip.trimEnd
            new.crop = clip.crop
            new.selfiePlacement = clip.selfiePlacement
            new.transition = clip.transition
            new.clipAudio = clip.clipAudio
            new.clipVolume = clip.clipVolume
            new.voiceNoteVolume = clip.voiceNoteVolume
            new.trackVolume = clip.trackVolume
            new.includesVoiceNote = clip.includesVoiceNote
            new.cameraLayout = clip.cameraLayout
            new.pipFrame = clip.pipFrame
            new.atmosphere = clip.atmosphere
            new.videoLook = clip.videoLook
            context.insert(new)
        }
        for card in project.textCards {
            let new = MovieTextCard(project: copy, position: card.position, text: card.text, look: card.look, duration: card.duration)
            new.transition = card.transition
            new.atmosphere = card.atmosphere
            new.voiceNoteID = card.voiceNoteID
            context.insert(new)
        }
        for overlay in project.overlays {
            context.insert(overlay.copy(into: copy))
        }
        for track in project.audioTracks {
            // The person's audio file is shared: both projects point at it until the last one goes.
            let new = MovieAudioTrack(kind: track.kind, relativePath: track.relativePath, startOffset: track.startOffset, gain: track.gain)
            new.gainEnvelope = track.gainEnvelope
            new.name = track.name
            new.recordedOver = track.recordedOver
            new.project = copy
            context.insert(new)
        }
        try save()
        return copy
    }

    func rename(_ project: MovieProject, to title: String) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != project.title else { return }
        project.title = title
        project.updatedAt = now()
        try save()
    }

    /// Deletes the project and its rendered file (F15). Copies saved to Photos or Files are not ours to touch.
    func delete(_ project: MovieProject) throws {
        let render = project.render?.relativePath
        let audio = project.audioTracks.map(\.relativePath)
        context.delete(project)
        try save()
        if let render { removeFile(render) }
        let stillUsed = Set(try context.fetch(FetchDescriptor<MovieAudioTrack>()).map(\.relativePath))
        for path in audio where !stillUsed.contains(path) { removeFile(path) }
    }

    /// Music and voice files the editor let go of (replaced or removed) once no project points at them; their paths are
    /// remembered while the editor is open so Undo can bring them back.
    func removeUnusedAudio(_ paths: Set<String>) {
        // Unread is not unused: a failed fetch removes nothing.
        guard let tracks = try? context.fetch(FetchDescriptor<MovieAudioTrack>()) else { return }
        let stillUsed = Set(tracks.map(\.relativePath))
        for path in paths where !stillUsed.contains(path) { removeFile(path) }
    }

    /// Keeps a finished render on its project; the one it replaces is deleted.
    func attach(_ render: MovieRender, to project: MovieProject) throws {
        let old = project.render?.relativePath
        project.render = render
        project.status = .rendered
        do {
            try save()
        } catch {
            // Not kept: the new file goes, the project keeps the render it had.
            context.rollback()
            if render.relativePath != old { removeFile(render.relativePath) }
            throw error
        }
        if let old, old != render.relativePath { removeFile(old) }
    }

    /// Projects whose rendered file has gone become drafts again; nothing else about them changes.
    func forgetMissingRenders() throws {
        var changed = false
        for project in try projects() {
            guard let render = project.render, !store.fileExists(render.relativePath) else { continue }
            logger.notice("Rendered movie file is missing; the project stays as a draft")
            project.render = nil
            project.status = .draft
            changed = true
        }
        if changed { try save() }
    }

    /// The clips a movie is made of: in order, without moments deleted since (they're skipped, never padded).
    static func liveClips(of project: MovieProject) -> [MovieClip] {
        project.orderedClips.filter { $0.moment.map { $0.deletedAt == nil && !$0.isInVault } ?? false }
    }

    /// The picture a movie shows on its card and page: the first of a moment that isn't locked (N27 R12); none when
    /// every one is.
    static func coverID(of project: MovieProject, locks: MomentLocks) -> UUID? {
        liveClips(of: project).compactMap(\.moment).first { !locks.isLocked($0) }?.id
    }

    /// A locked moment is in it: playing, editing or exporting it asks for the pattern while the locks are closed.
    /// A render holds every clip it was made of, Recently deleted's and the vault's too.
    static func hasLocked(_ project: MovieProject, locks: MomentLocks) -> Bool {
        let clips = project.render == nil ? liveClips(of: project) : project.orderedClips
        return clips.compactMap(\.moment).contains { locks.isLocked($0) || (project.render != nil && $0.isInVault) }
    }

    static func project(_ id: UUID, in context: ModelContext) -> MovieProject? {
        try? context.fetch(FetchDescriptor<MovieProject>(predicate: #Predicate { $0.id == id })).first
    }

    private func projects() throws -> [MovieProject] {
        try context.fetch(FetchDescriptor<MovieProject>())
    }

    private func moments(_ ids: [UUID]) throws -> [UUID: Moment] {
        let list = Array(Set(ids))
        let found = try context.fetch(FetchDescriptor<Moment>(predicate: #Predicate { list.contains($0.id) && $0.deletedAt == nil && !$0.isInVault }))
        return Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func save() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func removeFile(_ relativePath: String) {
        do {
            try store.remove(relativePath)
        } catch {
            logger.error("Removing a movie file failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension MovieStore {
    /// TX04: the words, stickers and effects a moment was filmed with come into a movie with its clip, to be changed
    /// there like any other; they ride with the clip wherever it goes. Once per moment: one already there stays as it is.
    static func adoptPieces(of moment: Moment, into project: MovieProject, in context: ModelContext) {
        guard !project.overlays.contains(where: { $0.momentID == moment.id }) else { return }
        for (index, piece) in moment.pieces.enumerated() {
            // A millisecond apart: pieces placed before filming all start at 0, and the movie draws a later start over
            // an earlier one, so they stay stacked as on the camera.
            let overlay = MovieOverlay(project: project, kind: piece.kind, start: piece.start + Double(index) * 0.001, duration: piece.duration)
            overlay.momentID = moment.id
            overlay.text = piece.text
            overlay.sticker = piece.sticker
            overlay.font = piece.font
            overlay.color = piece.color
            overlay.backing = piece.backing
            overlay.centerX = piece.centerX
            overlay.centerY = piece.centerY
            overlay.scale = piece.scale
            overlay.rotation = piece.rotation
            context.insert(overlay)
        }
    }
}

extension MovieOverlay {
    /// The same piece in another project (Duplicate, Undo): every setting, a new identity.
    func copy(into project: MovieProject, id: UUID = UUID()) -> MovieOverlay {
        let new = MovieOverlay(id: id, project: project, kind: kind, start: start, duration: duration)
        new.text = text
        new.stickerRaw = stickerRaw
        new.fontRaw = fontRaw
        new.colorRaw = colorRaw
        new.backingRaw = backingRaw
        new.centerX = centerX
        new.centerY = centerY
        new.scale = scale
        new.rotation = rotation
        new.momentID = momentID
        return new
    }
}
