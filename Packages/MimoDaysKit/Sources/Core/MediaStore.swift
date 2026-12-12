import CryptoKit
import Foundation

/// A file saved in the media store. `relativePath` is what models keep.
public struct StoredFile: Equatable, Sendable {
    public var relativePath: String
    /// SHA-256, lowercase hex.
    public var checksum: String
    public var byteCount: Int64
}

public enum MediaStoreError: Error, Equatable, Sendable {
    case invalidPath(String)
    case missing(String)
}

/// On-disk home for all media. Files are never overwritten: each write gets a new name,
/// lands in place atomically and comes back with its checksum.
public struct MediaStore: Sendable {
    public enum Area: String, CaseIterable, Sendable {
        /// Captured photos and videos, voice notes, imported files, the person's own audio. Never purged.
        case originals
        /// Composed previews, thumbnails, rendered movies. Rebuildable but kept.
        case derived
        /// Purgeable at any time; excluded from device backups.
        case cache
    }

    public let root: URL

    public init(root: URL) throws {
        self.root = root.standardizedFileURL
        for area in Area.allCases {
            var url = self.root.appendingPathComponent(area.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if area == .cache {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
            }
        }
    }

    /// Copies `source` into `area`. The copy is written to a temporary name first and moved into place,
    /// so a crash never leaves a half-written file under a real name.
    /// The same, off the caller's actor: a minute of video from two cameras copies and hashes for seconds, which
    /// mustn't hold the main thread (rev-capture 25).
    public func storeDetached(copyOf source: URL, in area: Area, fileExtension: String? = nil) async throws -> StoredFile {
        try await Task.detached(priority: .userInitiated) { try store(copyOf: source, in: area, fileExtension: fileExtension) }.value
    }

    public func store(copyOf source: URL, in area: Area, fileExtension: String? = nil) throws -> StoredFile {
        let relativePath = newRelativePath(area, fileExtension ?? source.pathExtension)
        let destination = url(forUnchecked: relativePath)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try FileManager.default.copyItem(at: source, to: staging)
            try protect(staging)
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        return try describe(relativePath)
    }

    /// Moves `source` (on the same volume, e.g. a file just unpacked from a backup) into `area` under a new name.
    public func store(moving source: URL, in area: Area, fileExtension: String? = nil) throws -> StoredFile {
        let relativePath = newRelativePath(area, fileExtension ?? source.pathExtension)
        let destination = url(forUnchecked: relativePath)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try protect(source)
        try FileManager.default.moveItem(at: source, to: destination)
        return try describe(relativePath)
    }

    /// Writes `data` into `area` atomically.
    public func store(_ data: Data, in area: Area, fileExtension: String) throws -> StoredFile {
        let relativePath = newRelativePath(area, fileExtension)
        let destination = url(forUnchecked: relativePath)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return try describe(relativePath)
    }

    /// Absolute URL for a stored path. Rejects paths that escape the store.
    public func url(for relativePath: String) throws -> URL {
        let url = url(forUnchecked: relativePath)
        guard url.path.hasPrefix(root.path + "/"), !relativePath.hasPrefix("/") else {
            throw MediaStoreError.invalidPath(relativePath)
        }
        return url
    }

    public func fileExists(_ relativePath: String) -> Bool {
        (try? url(for: relativePath)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// True when the file exists and still has `checksum`.
    public func verify(_ relativePath: String, checksum: String) throws -> Bool {
        let url = try url(for: relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return try Self.sha256(of: url) == checksum
    }

    public func remove(_ relativePath: String) throws {
        let url = try url(for: relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// Files in originals and derived that no record points to, e.g. after an interrupted save (leftover staging
    /// files among them). A file a record points to is never one, whatever its name.
    /// `before`: only files put there earlier, so one a save is writing now isn't taken for left over.
    public func orphans(referenced: Set<String>, before: Date = .distantFuture) throws -> [String] {
        try orphans(among: storedPaths(), referenced: referenced, before: before)
    }

    /// Every file in originals and derived.
    public func storedPaths() throws -> [String] {
        try [Area.originals, .derived].flatMap { try relativePaths(in: $0) }
    }

    public func orphans(among paths: [String], referenced: Set<String>, before: Date) throws -> [String] {
        paths.filter { path in
            guard !referenced.contains(path) else { return false }
            guard before < .distantFuture else { return true }
            // When the file took its place here: a copy keeps its source's creation and modification dates, not this one.
            let placed = try? url(forUnchecked: path).resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate
            return placed.map { $0 < before } ?? false
        }
        .sorted()
    }

    /// Every stored file goes, unpacked restores left by a stopped app too; the empty areas stay (S08 Delete all data).
    /// Tries every file even when one won't go, then throws the first failure.
    public func removeAll() throws {
        try remove(Area.allCases)
    }

    /// At launch: what a Delete All left behind goes on. The cache and unpacked restores here; originals and derived
    /// are the orphan sweep's, which keeps a moment taken since. True when there was one and it's now done.
    @discardableResult
    public func finishPendingErase() -> Bool {
        guard isErasePending else { return false }
        return (try? remove([.cache])) != nil
    }

    /// A Delete All isn't done yet.
    public var isErasePending: Bool { FileManager.default.fileExists(atPath: root.appending(path: Self.erasePending).path) }

    /// When the Delete All that isn't done yet began: what was made later isn't its to remove.
    public var erasePendingSince: Date? {
        (try? FileManager.default.attributesOfItem(atPath: root.appending(path: Self.erasePending).path))?[.creationDate] as? Date
    }

    /// Delete All has begun: until it's done, every launch empties the cache (a quit mid-way included). Kept as it
    /// is when already there, so it keeps the first attempt's time.
    public func markErasePending() {
        guard !isErasePending else { return }
        FileManager.default.createFile(atPath: root.appending(path: Self.erasePending).path, contents: nil)
    }

    /// How far a Delete All that isn't done yet got, kept in its marker: the wall clock can be set back, so what is
    /// still its to take is read from here, not from times (P5.2).
    public enum EraseStage: String, Sendable {
        /// Its records may still be here (also a marker from before stages were kept).
        case started = ""
        /// Its records are gone; the capture in review and the moment being written may still be there.
        case records
        /// Only files are left.
        case drafts
    }

    /// Nil when no Delete All is pending.
    public var eraseStage: EraseStage? {
        guard isErasePending else { return nil }
        let text = (try? String(contentsOf: root.appending(path: Self.erasePending), encoding: .utf8)) ?? ""
        return EraseStage(rawValue: text) ?? .started
    }

    /// Written over the marker in place, so it keeps the time the erase began.
    public func setEraseStage(_ stage: EraseStage) {
        guard isErasePending else { return }
        try? Data(stage.rawValue.utf8).write(to: root.appending(path: Self.erasePending))
    }

    /// The erase didn't happen after all (its records stayed).
    public func clearErasePending() {
        try? FileManager.default.removeItem(at: root.appending(path: Self.erasePending))
    }

    private func remove(_ areas: [Area]) throws {
        markErasePending()
        var failure: (any Error)?
        func attempt(_ work: () throws -> Void) {
            do { try work() } catch { failure = failure ?? error }
        }
        for area in areas {
            let folder = root.appendingPathComponent(area.rawValue, isDirectory: true)
            attempt {
                for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                    attempt { try FileManager.default.removeItem(at: item) }
                }
            }
        }
        attempt { try removeStaging() }
        // Left in place on a failure: tried again at every launch until it's done (the cache isn't in the orphan sweep).
        if let failure { throw failure }
        try? FileManager.default.removeItem(at: root.appending(path: Self.erasePending))
    }

    private static let erasePending = ".erase-pending"

    /// Folders a restore unpacks into next to the areas (`.restore-…`); one left by an app that was stopped
    /// mid-restore holds private media nothing points to.
    public func removeStaging() throws {
        let items = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [])
        for item in items where item.lastPathComponent.hasPrefix(Self.stagingPrefix) {
            try FileManager.default.removeItem(at: item)
        }
    }

    public static let stagingPrefix = ".restore-"

    public func clearCache() throws {
        let cache = root.appendingPathComponent(Area.cache.rawValue, isDirectory: true)
        for item in try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: item)
        }
    }

    /// Bytes used per area, for the Storage screen.
    public func usage() throws -> [Area: Int64] {
        var result: [Area: Int64] = [:]
        for area in Area.allCases {
            result[area] = try relativePaths(in: area).reduce(Int64(0)) { sum, path in
                let size = try url(forUnchecked: path).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                return sum + Int64(size)
            }
        }
        return result
    }

    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Private

    /// `<area>/<first two hex digits>/<uuid>.<ext>` keeps folders small.
    private func newRelativePath(_ area: Area, _ fileExtension: String) -> String {
        let name = UUID().uuidString.lowercased()
        let file = fileExtension.isEmpty ? name : "\(name).\(fileExtension.lowercased())"
        return "\(area.rawValue)/\(name.prefix(2))/\(file)"
    }

    private func url(forUnchecked relativePath: String) -> URL {
        root.appendingPathComponent(relativePath).standardizedFileURL
    }

    private func describe(_ relativePath: String) throws -> StoredFile {
        let url = url(forUnchecked: relativePath)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return StoredFile(relativePath: relativePath, checksum: try Self.sha256(of: url), byteCount: Int64(size))
    }

    private func protect(_ url: URL) throws {
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }

    private func relativePaths(in area: Area) throws -> [String] {
        let base = root.appendingPathComponent(area.rawValue, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var result: [String] = []
        for case let url as URL in enumerator where (try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            result.append(String(url.standardizedFileURL.path.dropFirst(root.path.count + 1)))
        }
        return result
    }
}
