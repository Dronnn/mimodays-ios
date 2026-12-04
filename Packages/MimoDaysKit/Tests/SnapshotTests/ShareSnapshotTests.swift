import Core
import DesignSystem
import Foundation
@testable import ShareFeature
import SwiftUI
import Testing
import TestSupport
import UIKit

/// P3d: Add to MimoDays in another app's Share: photos and a video, words, both, and nothing usable.
@MainActor
@Suite(.tags(.snapshot), .serialized)
struct ShareSnapshotTests {
    private let variants = [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark), SnapshotVariant(.iPhone, .light, .accessibilityExtraLarge)]
    private let time = CaptureTime(instant: Date(timeIntervalSince1970: 1_794_408_125), timeZone: .gmt)

    private func model(photos: Int, videoAt: Int? = nil, liveAt: Set<Int> = [], words: String? = nil, places: Bool = true) -> ShareModel {
        let model = ShareModel(providers: [], inbox: nil)
        var previews: [ShareModel.Preview] = (0..<photos).map { index in
            ShareModel.Preview(
                id: index, kind: index == videoAt ? .video(duration: 12) : .photo(isLivePhoto: liveAt.contains(index)), capturedAt: time,
                isUndated: false, hasPlace: places
            )
        }
        if let words { previews.append(ShareModel.Preview(id: photos, kind: .text(words), capturedAt: time, isUndated: false, hasPlace: false)) }
        model.previews = previews
        let image = UIImage(contentsOfFile: Fixture.backPhoto.url.path(percentEncoded: false))
        for index in 0..<photos { model.thumbnails[index] = image }
        model.phase = previews.isEmpty ? .empty : .ready
        return model
    }

    private func screen(_ model: ShareModel) -> some View {
        ShareView(model: model) { _ in }
    }

    @Test func photosAndAVideo() {
        assertScreenSnapshots(of: screen(model(photos: 5, videoAt: 2, liveAt: [0])), variants: variants + SnapshotVariant.languages)
    }

    @Test func words() {
        let words = "The best soup in Yerevan is at the little place behind the market. Ask for the one with sorrel."
        assertScreenSnapshots(of: screen(model(photos: 0, words: words)), variants: variants)
    }

    @Test func photosAndWords() {
        assertScreenSnapshots(of: screen(model(photos: 2, words: "https://mimodays.mrmaier.com", places: false)), variants: [SnapshotVariant(.iPhone, .light)])
    }

    @Test func nothingUsable() {
        assertScreenSnapshots(of: screen(model(photos: 0)), variants: [SnapshotVariant(.iPhone, .light), SnapshotVariant(.iPhone, .dark)])
    }
}
