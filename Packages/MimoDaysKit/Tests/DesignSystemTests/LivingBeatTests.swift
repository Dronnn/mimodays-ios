@testable import DesignSystem
import Testing

/// P4.2: small motions with rests between them.
struct LivingBeatTests {
    private let beat = LivingBeat(period: 8, length: 2.6, seed: 11, kinds: 4)

    @Test func motionsAreShortAndRestsAreLonger() {
        var moving = 0.0, kinds = Set<Int>()
        let hour = 3600.0
        for step in 0..<Int(hour * 10) {
            if let motion = beat.motion(at: 1_000_000 + Double(step) / 10) {
                moving += 0.1
                kinds.insert(motion.kind)
                #expect(motion.progress >= 0 && motion.progress < 1)
            }
        }
        #expect(moving > hour * 0.1 && moving < hour * 0.3, "about one motion in every two periods")
        #expect(kinds == [0, 1, 2, 3])
    }

    @Test func theNextMotionIsWhereOneStarts() {
        let time = 1_000_000.0
        let next = beat.next(after: time)
        #expect(next >= time)
        #expect(beat.motion(at: next + 0.01) != nil)
        if next > time { #expect(beat.motion(at: next - 0.05) == nil) }
    }
}
