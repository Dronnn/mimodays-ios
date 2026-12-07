import SwiftUI

public extension EnvironmentValues {
    /// P4.2: the wordmark and the camera button move a little now and then; snapshots keep them still.
    @Entry var livingMarks = true
}

/// P4.2: when a small motion plays. Every `period` seconds at most one, at a random moment in it, some periods
/// skipped: rests of uneven length between them, the same on every launch.
public struct LivingBeat: Sendable {
    public let period: Double
    public let length: Double
    public let seed: UInt64
    /// How many kinds of motion take turns, at random.
    public let kinds: Int

    public init(period: Double, length: Double, seed: UInt64, kinds: Int) {
        self.period = period
        self.length = length
        self.seed = seed
        self.kinds = kinds
    }

    /// The motion playing at `time` (seconds since the reference date): which kind, and how far in, 0...1.
    public func motion(at time: Double) -> (kind: Int, progress: Double)? {
        let cycle = (time / period).rounded(.down)
        guard let start = start(of: cycle), time >= start, time < start + length else { return nil }
        return (Int(random(cycle, 2) * Double(kinds)) % kinds, (time - start) / length)
    }

    /// The next moment something moves: now if it already does.
    public func next(after time: Double) -> Double {
        if motion(at: time) != nil { return time }
        var cycle = (time / period).rounded(.down)
        for _ in 0..<64 {
            if let start = start(of: cycle), start > time { return start }
            cycle += 1
        }
        return time + period
    }

    /// Where in its period a motion starts; nil: this period rests.
    private func start(of cycle: Double) -> Double? {
        guard random(cycle, 0) > 0.3 else { return nil }
        return cycle * period + random(cycle, 1) * max(period - length, 0)
    }

    /// 0..<1, fixed for the cycle and the draw.
    private func random(_ cycle: Double, _ draw: UInt64) -> Double {
        var x = UInt64(bitPattern: Int64(cycle)) &* 0x9E37_79B9_7F4A_7C15 ^ seed &* 0xBF58_476D_1CE4_E5B9 ^ draw &* 0x94D0_49BB_1331_11EB
        x ^= x >> 30
        x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 27
        x = x &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(1 << 53)
    }
}

/// Redraws at 30 fps while a motion plays and not at all while it rests.
struct LivingSchedule: TimelineSchedule {
    let beat: LivingBeat

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries { Entries(date: startDate, beat: beat, first: true) }

    struct Entries: Sequence, IteratorProtocol {
        var date: Date
        let beat: LivingBeat
        var first: Bool

        mutating func next() -> Date? {
            if first {
                first = false
                return date
            }
            let now = date.timeIntervalSinceReferenceDate
            let step = beat.motion(at: now) != nil ? now + 1.0 / 30 : beat.next(after: now)
            date = Date(timeIntervalSinceReferenceDate: Swift.max(step, now + 1.0 / 30))
            return date
        }
    }
}

/// Plays `content` with the motion of the moment; still with Reduce Motion, off screen and in snapshots.
struct LivingTimeline<Content: View>: View {
    let beat: LivingBeat
    @ViewBuilder let content: (_ motion: (kind: Int, progress: Double)?) -> Content
    @Environment(\.livingMarks) private var living
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    var body: some View {
        Group {
            if living, !reduceMotion, isShown {
                TimelineView(LivingSchedule(beat: beat)) { context in
                    content(beat.motion(at: context.date.timeIntervalSinceReferenceDate))
                }
            } else {
                content(nil)
            }
        }
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
    }
}

/// Rises and falls once over a motion: nothing at its ends.
private func swell(_ progress: Double) -> Double { sin(.pi * progress) }

// MARK: - Wordmark

/// P4.2: "MimoDays" in hand-drawn letters. Now and then one small motion runs through it, letter by letter: a coral
/// glow, a stretch up and down, a stadium wave a couple of points high, or the whole word leaning a little out of
/// shape; then it rests.
public struct LivingWordmark: View {
    public static let size = CGSize(width: 103.7, height: 33)
    private static let beat = LivingBeat(period: 8, length: 2.6, seed: 11, kinds: 4)
    /// Room for the wave to leave the word's box.
    private static let margin: CGFloat = 5

    public init() {}

    public var body: some View {
        LivingTimeline(beat: Self.beat) { motion in
            if let motion {
                Canvas { context, _ in draw(motion, in: &context) } symbols: {
                    mark.tag(0)
                    Icon.brandWordmark.image.resizable().foregroundStyle(ColorToken.actionCoral.color)
                        .frame(width: Self.size.width, height: Self.size.height)
                        .tag(1)
                }
                    .frame(width: Self.size.width + Self.margin * 2, height: Self.size.height + Self.margin * 2)
                    .padding(-Self.margin)
            } else {
                mark
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private var mark: some View {
        ZStack {
            Icon.brandWordmark.image.resizable().foregroundStyle(ColorToken.textPrimary.color)
            Icon.brandWordmarkStar.image.resizable().foregroundStyle(ColorToken.actionCoral.color)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func draw(_ motion: (kind: Int, progress: Double), in context: inout GraphicsContext) {
        guard let word = context.resolveSymbol(id: 0), let glow = context.resolveSymbol(id: 1) else { return }
        let box = CGRect(origin: CGPoint(x: Self.margin, y: Self.margin), size: Self.size)
        let p = motion.progress
        let rise = swell(p)

        if motion.kind == 3 {
            // Leaning out of shape along a slant, back and forth once.
            let stretch = 0.035 * rise * sin(2 * .pi * p)
            context.translateBy(x: box.midX, y: box.midY)
            context.rotate(by: .degrees(-35))
            context.scaleBy(x: 1 + stretch, y: 1 - stretch * 0.7)
            context.rotate(by: .degrees(35))
            context.translateBy(x: -box.midX, y: -box.midY)
            context.draw(word, in: box)
            return
        }
        // A wave from the first letter to the last, a letter or so wide.
        let crest = -0.15 + 1.3 * p
        let strips = 52
        let width = box.width / CGFloat(strips)
        for index in 0..<strips {
            let x = box.minX + CGFloat(index) * width
            let along = (Double(index) + 0.5) / Double(strips)
            let g = exp(-pow((along - crest) / 0.09, 2))
            context.drawLayer { strip in
                strip.clip(to: Path(CGRect(x: x - 0.3, y: 0, width: width + 0.6, height: box.maxY + Self.margin)))
                switch motion.kind {
                case 1:
                    strip.translateBy(x: 0, y: box.midY)
                    strip.scaleBy(x: 1, y: 1 + 0.1 * g)
                    strip.translateBy(x: 0, y: -box.midY)
                case 2:
                    strip.translateBy(x: 0, y: -2.5 * g)
                default:
                    break
                }
                strip.draw(word, in: box)
                if motion.kind == 0, g > 0.01 {
                    strip.opacity = 0.8 * g
                    strip.draw(glow, in: box)
                }
            }
        }
    }
}

// MARK: - Wobble

/// P4.2: a shape that now and then pulses, stretches along a slant or shivers, a few points at most.
public enum LivingWobble: Sendable {
    /// Today's camera button: its disk and ring.
    case button
    /// The camera on it, on its own time.
    case icon

    var beat: LivingBeat {
        switch self {
        case .button: LivingBeat(period: 7.5, length: 1.8, seed: 23, kinds: 3)
        case .icon: LivingBeat(period: 6.3, length: 1.5, seed: 47, kinds: 4)
        }
    }
}

public extension View {
    func livingWobble(_ wobble: LivingWobble) -> some View {
        LivingTimeline(beat: wobble.beat) { motion in
            self.modifier(WobbleEffect(wobble: wobble, motion: motion))
        }
    }
}

private struct WobbleEffect: ViewModifier {
    let wobble: LivingWobble
    let motion: (kind: Int, progress: Double)?

    func body(content: Content) -> some View {
        let p = motion?.progress ?? 0
        let rise = swell(p)
        let kind = motion?.kind ?? -1
        var scale = 1.0, stretch = 0.0, slant = Angle.degrees(30), turn = 0.0, offset = CGSize.zero
        switch (wobble, kind) {
        case (.button, 0), (.icon, 0):
            // A soft pulse, twice.
            scale = 1 + (wobble == .button ? 0.035 : 0.07) * rise * sin(4 * .pi * p)
        case (.button, 1):
            stretch = 0.045 * rise * sin(2 * .pi * p)
            slant = .degrees(-40)
        case (.button, 2), (.icon, 2):
            // A shiver sideways.
            offset.width = (wobble == .button ? 1.4 : 1.8) * rise * sin(2 * .pi * 7 * p)
        case (.icon, 1):
            turn = 6 * rise * sin(2 * .pi * 1.5 * p)
        case (.icon, 3):
            offset.height = -3 * rise
            stretch = 0.05 * rise * sin(2 * .pi * p)
            slant = .degrees(25)
        default:
            break
        }
        return content
            .rotationEffect(slant)
            .scaleEffect(x: (1 + stretch) * scale, y: (1 - stretch) * scale)
            .rotationEffect(-slant)
            .rotationEffect(.degrees(turn))
            .offset(offset)
    }
}
