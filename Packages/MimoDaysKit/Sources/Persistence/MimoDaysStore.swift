import Core
import Foundation
import SwiftData

// Current model names: the newest schema. A shipped version is never edited; a new one copies it and adds a stage.
public typealias Moment = SchemaV4.Moment
public typealias MomentMedia = SchemaV4.MomentMedia
public typealias MomentVoiceNote = SchemaV4.MomentVoiceNote
public typealias MomentLocation = SchemaV4.MomentLocation
public typealias SurpriseSchedule = SchemaV4.SurpriseSchedule
public typealias SurprisePrompt = SchemaV4.SurprisePrompt
public typealias MomentCollection = SchemaV4.MomentCollection
public typealias CollectionMembership = SchemaV4.CollectionMembership
public typealias MovieProject = SchemaV4.MovieProject
public typealias MovieClip = SchemaV4.MovieClip
public typealias MovieTextCard = SchemaV4.MovieTextCard
public typealias MovieAudioTrack = SchemaV4.MovieAudioTrack
public typealias ExportJob = SchemaV4.ExportJob
public typealias BackupManifest = SchemaV4.BackupManifest
public typealias AppPreferences = SchemaV4.AppPreferences
public typealias HiddenDay = SchemaV4.HiddenDay
public typealias LockedDay = SchemaV4.LockedDay

/// Every schema version in order. Each new version adds a migration stage; versions are never edited once shipped.
public enum MimoDaysMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] { [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self] }
    /// 1.0.5 → 1.0.7: new optional fields and `HiddenDay`; nothing to convert.
    public static var stages: [MigrationStage] { [
        .lightweight(fromVersion: SchemaV1.self, toVersion: SchemaV2.self),
        .lightweight(fromVersion: SchemaV2.self, toVersion: SchemaV3.self),
        .lightweight(fromVersion: SchemaV3.self, toVersion: SchemaV4.self),
    ] }
}

public enum MimoDaysStore {
    public static var schema: Schema { Schema(versionedSchema: SchemaV4.self) }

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
