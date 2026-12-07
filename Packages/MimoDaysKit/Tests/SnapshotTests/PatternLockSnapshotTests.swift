@testable import AppFeature
import DesignSystem
import Core
import Foundation
import Persistence
import SwiftData
import SwiftUI
import Testing
import TestSupport

/// N27 §X3: the pattern's screens, PL01-PL05b.
@MainActor
@Suite(.tags(.snapshot), .serialized)
struct PatternLockSnapshotTests {
    private let variants = [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]

    private func pattern(grid: Int = 3, dots: [Int] = [0, 1, 2, 4, 6, 7, 8]) -> PatternLock {
        let lock = PatternLock(keeper: MemoryPatternKeeper(), defaults: nil)
        lock.set(Pattern(grid: grid, dots: dots))
        return lock
    }

    private func page(_ view: some View) -> some View {
        NavigationStack { view.toolbar(.hidden, for: .navigationBar) }
            .environment(AppRouter())
    }

    /// PL01: App Lock with "Face ID, then pattern", a 3 × 3 pattern, the vault.
    @Test func privacyWithPattern() {
        var settings = PrivacySettings()
        settings.appLock = true
        settings.unlockWith = .faceIDThenPattern
        assertScreenSnapshots(
            of: page(PrivacySettingsView(
                settings: Binding { settings } set: { settings = $0 }, biometry: .faceID, unlockWith: .faceIDThenPattern,
                patternGrid: 3, placeCount: 3, turnOnLock: { true }, removePlaces: {}
            )),
            variants: variants + SnapshotVariant.languages
        )
    }

    /// PL02 / PL02b: a new pattern on 3 × 3 and 5 × 5.
    @Test(arguments: [3, 5]) func newPattern(grid: Int) {
        assertScreenSnapshots(of: PatternSetupView(grid: grid) { _ in }, variants: variants, testName: "newPattern\(grid)")
    }

    /// PL03: draw it again, with the warning.
    @Test func drawItAgain() {
        assertScreenSnapshots(of: PatternSetupView(grid: 4, first: [0, 5, 10, 15, 11]) { _ in }, variants: variants + SnapshotVariant.languages)
    }

    /// PL03: both drawings matched: the pattern, the warning and Save.
    @Test func patternReady() {
        assertScreenSnapshots(of: PatternSetupView(grid: 4, first: [0, 5, 10, 15, 11], ready: true) { _ in }, variants: variants + SnapshotVariant.languages)
    }

    /// PL04: the lock screen after Face ID.
    @Test func lockScreenWithPattern() {
        assertScreenSnapshots(of: AppLockView(biometry: .faceID, pattern: pattern(), afterFaceID: true) {}, variants: variants + SnapshotVariant.languages)
    }

    /// PL05b: too many tries.
    @Test func waiting() {
        let lock = pattern()
        for _ in 0..<PatternLock.freeTries { _ = lock.check([8, 7, 6, 3]) }
        assertScreenSnapshots(of: AppLockView(biometry: .faceID, pattern: lock, afterFaceID: false) {}, variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// PL07: locked moments as the Mosaic, the square tiles and Today's strip show them.
    @Test func lockedCovers() {
        let item = MemoryItem(
            id: UUID(), localDay: 2026_11_11, capturedAt: Date(timeIntervalSince1970: 1_794_456_000), timeZoneID: "UTC",
            mediaType: .photo, origin: .manual, isFavorite: true, isLocked: true
        )
        let covers = VStack(spacing: 24) {
            MosaicPiece(item: item, detail: TileDetail(duration: 3, hasVoiceNote: true), image: nil)
                .frame(width: 220, height: 300)
            HStack(spacing: 16) {
                MemoryTile(item: item, detail: nil, image: nil).frame(width: 110)
                StripTile(image: nil, style: StripTile.styles[0], isCovered: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ColorToken.canvas.color.ignoresSafeArea())
        assertScreenSnapshots(of: covers, variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }

    /// PL08: a locked moment opened, Face ID allowed.
    @Test func lockedMoment() {
        var settings = PrivacySettings()
        settings.lockedOpenWithFaceID = true
        let preferences = PrivacyPreferences.privacy(nil)
        preferences.value = settings
        let lock = AppLock(settings: { settings }, pattern: pattern(), biometry: .faceID, authenticate: { _ in false })
        assertScreenSnapshots(
            of: LockedMomentPage().environment(lock).environment(preferences).background(ColorToken.canvas.color.ignoresSafeArea()),
            variants: variants + SnapshotVariant.languages
        )
    }

    private func vaultModel() throws -> (MemoriesModel, MediaLibrary) {
        let container = try TestStore.container()
        Self.containers.append(container)
        let store = try MediaStore(root: FileManager.default.temporaryDirectory.appending(path: "VaultSnapshots-\(UUID().uuidString)"))
        let model = MemoriesModel(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline())
        model.showsVault = true
        return (model, MediaLibrary(context: container.mainContext, store: store, thumbnails: ThumbnailPipeline()))
    }

    private static var containers: [ModelContainer] = []

    /// PL12: the empty vault.
    @Test func vaultEmpty() throws {
        let (model, library) = try vaultModel()
        assertScreenSnapshots(
            of: VaultScreen(model: model, thisYear: 2026) {}.environment(\.mediaLibrary, library),
            variants: variants + SnapshotVariant.languages
        )
    }

    /// PL10b: the pad grown over the blurred app.
    @Test func vaultPad() throws {
        let (model, _) = try vaultModel()
        let app = VStack(spacing: 12) {
            ForEach(0..<6) { index in
                RoundedRectangle(cornerRadius: 18).fill(index.isMultiple(of: 2) ? ColorToken.actionCoral.color : ColorToken.accentMint.color)
                    .frame(height: 110)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ColorToken.canvas.color.ignoresSafeArea())
        assertScreenSnapshots(
            of: app.overlay { VaultRoot(stage: .pattern, pattern: pattern(), model: model, thisYear: 2026, grown: true, opened: {}, close: {}) },
            variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)]
        )
    }

    /// The pad with a line through it on each grid: dots and line a hair off true.
    @Test func pads() {
        let pads = VStack(spacing: 10) {
            PatternPad(grid: 3, shown: [0, 1, 2, 4, 6, 7, 8]) { _ in .accepted }
            PatternPad(grid: 4, shown: [0, 5, 10, 15, 11, 7, 3]) { _ in .accepted }
            PatternPad(grid: 5, shown: [20, 16, 12, 8, 4, 9, 14, 19, 24]) { _ in .accepted }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
        .background(ColorToken.canvas.color.ignoresSafeArea())
        assertScreenSnapshots(of: pads, variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }
}
