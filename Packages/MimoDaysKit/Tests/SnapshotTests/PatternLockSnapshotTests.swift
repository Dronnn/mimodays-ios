@testable import AppFeature
import DesignSystem
import Foundation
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
