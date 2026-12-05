import Core
import Foundation
import SwiftData

// Current model names: the newest schema. A shipped version is never edited; a new one copies it and adds a stage.
public typealias Moment = SchemaV6.Moment
public typealias MomentMedia = SchemaV6.MomentMedia
public typealias MomentVoiceNote = SchemaV6.MomentVoiceNote
public typealias MomentLocation = SchemaV6.MomentLocation
public typealias SurpriseSchedule = SchemaV6.SurpriseSchedule
public typealias SurprisePrompt = SchemaV6.SurprisePrompt
public typealias MomentCollection = SchemaV6.MomentCollection
public typealias CollectionMembership = SchemaV6.CollectionMembership
public typealias MovieProject = SchemaV6.MovieProject
public typealias MovieClip = SchemaV6.MovieClip
public typealias MovieTextCard = SchemaV6.MovieTextCard
public typealias MovieAudioTrack = SchemaV6.MovieAudioTrack
public typealias ExportJob = SchemaV6.ExportJob
public typealias BackupManifest = SchemaV6.BackupManifest
public typealias AppPreferences = SchemaV6.AppPreferences
public typealias HiddenDay = SchemaV6.HiddenDay
public typealias LockedDay = SchemaV6.LockedDay

/// Every schema version in order. Each new version adds a migration stage; versions are never edited once shipped.
public enum MimoDaysMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] { [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self] }
    /// 1.0.5 → 1.0.7: new optional fields and `HiddenDay`; nothing to convert.
    public static var stages: [MigrationStage] { [
        .lightweight(fromVersion: SchemaV1.self, toVersion: SchemaV2.self),
        .lightweight(fromVersion: SchemaV2.self, toVersion: SchemaV3.self),
        .lightweight(fromVersion: SchemaV3.self, toVersion: SchemaV4.self),
        .lightweight(fromVersion: SchemaV4.self, toVersion: SchemaV5.self),
        .lightweight(fromVersion: SchemaV5.self, toVersion: SchemaV6.self),
    ] }
}

public enum MimoDaysStore {
    public static var schema: Schema { Schema(versionedSchema: SchemaV6.self) }

    /// The app's container. `url` nil uses the default store location; tests pass `inMemory: true`.
    public static func makeContainer(inMemory: Bool = false, url: URL? = nil) throws -> ModelContainer {
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else if let url {
            configuration = ModelConfiguration(schema: schema, url: url)
        } else {
            configuration = ModelConfiguration(schema: schema)
        }
        return try ModelContainer(for: schema, migrationPlan: MimoDaysMigrationPlan.self, configurations: configuration)
    }
}


public extension Moment {
    /// Creates a moment whose day and time zone come from one capture time, so they can't disagree.
    convenience init(
        id: UUID = UUID(), captured: CaptureTime, origin: MomentOrigin, mediaType: MediaType, promptID: UUID? = nil, createdAt: Date
    ) {
        self.init(
            id: id, capturedAt: captured.instant, timeZoneID: captured.timeZoneID, localDay: captured.localDay.key,
            origin: origin, mediaType: mediaType, promptID: promptID, createdAt: createdAt
        )
    }

    var captureTime: CaptureTime { CaptureTime(instant: capturedAt, timeZoneID: timeZoneID) }
}
