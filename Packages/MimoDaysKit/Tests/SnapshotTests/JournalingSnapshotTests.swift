@testable import AppFeature
@testable import Core
import Foundation
import SwiftUI
import Testing
import TestSupport

/// P8.12 DD04, DD05 and the nothing-to-add state.
@MainActor
@Suite(.tags(.snapshot))
struct JournalingSnapshotTests {
    private func sheet(_ fixture: LaunchConfiguration.JournalingFixture, leaveOut: (media: [Int], facts: [Int]) = ([], [])) async throws -> JournalingSheet {
        let pick = try fixture.pick()
        let model = JournalingModel { pick }
        await model.start()
        leaveOut.media.forEach(model.toggleMedia)
        leaveOut.facts.forEach(model.toggleFact)
        return JournalingSheet(model: model) { _ in }
    }

    /// P5.1 DD04 v2: everything kept, the first time.
    @Test func journalingEverything() async throws {
        assertScreenSnapshots(of: try await sheet(.everything), variants: SnapshotVariant.standard + SnapshotVariant.languages)
    }

    /// DD04 v2b: some left out.
    @Test func journalingSomeLeftOut() async throws {
        assertScreenSnapshots(of: try await sheet(.everything, leaveOut: ([1], [1, 2, 4])), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
            SnapshotVariant(.iPhone, .light, rightToLeft: true),
        ])
    }

    /// Only a prompt: Write a moment.
    @Test func journalingPrompt() async throws {
        assertScreenSnapshots(of: try await sheet(.prompt), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)])
    }

    @Test func journalingUnsupported() async throws {
        assertScreenSnapshots(of: try await sheet(.nothing), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
        ] + SnapshotVariant.languages)
    }

    /// DD05: Write a moment with the suggestion's prompt as the hint.
    @Test func journalingWritingPrompt() {
        let model = WriteMomentModel(
            now: CaptureTime(instant: Date(timeIntervalSince1970: 1_794_407_820), timeZone: .gmt), drafts: nil, prompt: "What made you smile today?"
        )
        assertScreenSnapshots(of: WriteMomentView(model: model), variants: [
            SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge),
            SnapshotVariant(.iPhone, .light, rightToLeft: true),
        ] + SnapshotVariant.languages)
    }
}
