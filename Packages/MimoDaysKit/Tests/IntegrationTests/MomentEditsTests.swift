import Foundation
import Persistence
import Testing

/// N13/N23/N25: what's done to a moment without touching its files.
struct MomentEditsTests {
    @Test func theSlowPartStaysInsideTheVideo() {
        var edits = MomentEdits(frameRate: 240)
        #expect(edits.slowSpan(duration: 8) == TimeSpan(start: 2, end: 6), "the middle half by default")
        edits.slowPart = TimeSpan(start: 3, end: 14)
        #expect(edits.slowSpan(duration: 10) == TimeSpan(start: 3, end: 10))
        edits.slowPart = TimeSpan(start: 12, end: 14)
        #expect(edits.slowSpan(duration: 10) == TimeSpan(start: 2.5, end: 7.5), "a part past the end falls back to the middle")
        #expect(MomentEdits(frameRate: 30).slowSpan(duration: 10) == nil)
    }

    @Test func aLookIsClampedAndNoneDrawsNothing() {
        #expect(VideoLook(kind: .warm, strength: 3).strength == 1)
        #expect(VideoLook(kind: VideoLookKind.none).isNone && VideoLook(kind: .warm, strength: 0).isNone)
        #expect(MomentEdits(trim: TimeSpan(start: 1, end: 3)).selfieSpan == TimeSpan(start: 1, end: 3))
        #expect(TimeSpan(start: 4, end: 2).duration == 0)
    }
}
