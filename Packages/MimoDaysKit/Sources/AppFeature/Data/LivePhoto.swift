import Core
import Persistence

extension Moment {
    /// P8.6: the paired motion of an imported Live Photo.
    var livePhotoMotion: MomentMedia? { media.first { $0.role == .livePhotoMotion } }

    /// How long a movie can play it: a video's length, a Live Photo's motion; nil for a still.
    var movieVideoDuration: Double? {
        if mediaType == .video { return media.compactMap(\.duration).max() ?? MovieSelection.photoSeconds }
        return livePhotoMotion.map { $0.duration ?? MovieSelection.photoSeconds }
    }
}
