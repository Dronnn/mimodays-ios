@testable import AppFeature
@testable import Core
import Foundation
import Persistence
import SnapshotTesting
import SwiftUI
import Testing
import TestSupport

/// N13 (§X8 TR02/TR03): Trim's handles, cameras and the Keep the whole video switch.
@MainActor
@Suite(.tags(.snapshot))
struct TrimSnapshotTests {
    private func session() async throws -> (ReviewModel, TrimSession) {
        let engine = SimulatedCaptureEngine()
        _ = await engine.start()
        var clip = try await engine.record(limit: .seconds(1))
        clip.duration = 6
        let review = ReviewModel(capture: CaptureResult(
            media: .video(clip), window: .init(), capturedAt: CaptureTime(instant: Date(timeIntervalSince1970: 1_794_407_820), timeZone: .gmt)
        ))
        review.autoplays = false
        return (review, try #require(review.trimSession()))
    }

    /// TR02: both cameras, 0:01 - 0:05.
    @Test func bothCameras() async throws {
        let (review, session) = try await session()
        defer { review.discard() }
        session.model.setStart(1)
        session.model.setEnd(5)
        assertScreenSnapshots(of: MomentTrimView(model: session.model, video: session.video) { _, _ in }, variants: [SnapshotVariant(.iPhone, .light)])
    }

    /// TR03: the selfie's own ends, the whole video kept off.
    @Test func selfieAlone() async throws {
        let (review, session) = try await session()
        defer { review.discard() }
        session.model.camera = .selfie
        session.model.setStart(2)
        session.model.keepsWhole = false
        assertScreenSnapshots(of: MomentTrimView(model: session.model, video: session.video) { _, _ in }, variants: [SnapshotVariant(.iPhone, .light)])
    }
}
