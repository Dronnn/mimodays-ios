import CoreHaptics
import DesignSystem
import SwiftUI

/// N17 CC01-CC04: confetti or fireworks over the screen it happened on, the message on a paper card, and our own
/// haptics in time with the pieces. About 2.5 s; a tap ends it. Reduce Motion: the message only, fading in and out.
struct CelebrationOverlay: View {
    let celebration: Celebration
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var shown = false
    @State private var haptics = CelebrationHaptics()

    static let length: TimeInterval = 2.6

    var body: some View {
        ZStack {
            if !reduceMotion {
                TimelineView(.animation) { timeline in
                    Canvas { context, size in
                        CelebrationPieces(kind: celebration.kind, size: size).draw(in: &context, at: timeline.date.timeIntervalSince(start))
                    }
                }
                .ignoresSafeArea()
                .accessibilityHidden(true)
            }
            CelebrationMessage(celebration: celebration)
                .scaleEffect(shown || reduceMotion ? 1 : 0.85)
                .padding(.horizontal, 36)
        }
        .opacity(shown ? 1 : 0)
        .contentShape(Rectangle())
        .onTapGesture(perform: finish)
        .accessibilityAction(.escape, finish)
        .accessibilityIdentifier("celebration")
        .task {
            start = .now
            withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 0.35, bounce: 0.35)) { shown = true }
            if !reduceMotion { haptics.play(celebration.kind) }
            AccessibilityNotification.Announcement(celebration.announcement).post()
            try? await Task.sleep(for: .seconds(Self.length))
            finish()
        }
    }

    private func finish() {
        guard shown else { return }
        haptics.stop()
        withAnimation(.easeIn(duration: 0.3)) { shown = false } completion: { done() }
    }
}

/// The big line on hand-cut paper (CC01).
struct CelebrationMessage: View {
    let celebration: Celebration

    var body: some View {
        VStack(spacing: 8) {
            Text(celebration.title)
                .textStyle(TextStyle(.heading, size: 34, weight: 650, relativeTo: .largeTitle, maximumScale: 1.35))
                .foregroundStyle(ColorToken.textPrimary.color)
            Text(celebration.line)
                .textStyle(TextStyle(.label, size: 17, weight: 500, lineHeight: 1.2, relativeTo: .body))
                .foregroundStyle(ColorToken.textBody.color)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: 330)
        .background {
            ColorToken.surfaceCard.color
                .mask { Icon.shapeButton.image.resizable() }
                .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Pieces

/// Confetti and fireworks as a function of time, drawn in a Canvas: the same seed draws the same pieces, so the
/// haptics can be timed to them. Hand-cut pieces in the palette, little streamers, bent rays with sparks.
struct CelebrationPieces {
    let kind: Celebration.Kind
    let size: CGSize

    /// When each firework bursts; its launch streak rises for `launch` before. The haptics pop at the same times.
    static let bursts: [(time: TimeInterval, x: CGFloat, y: CGFloat, color: ColorToken)] = [
        (0.45, 0.72, 0.16, .actionCoral), (0.95, 0.24, 0.22, .accentApricot), (1.45, 0.5, 0.62, .accentSage), (1.9, 0.86, 0.66, .accentApricot),
    ]
    static let launch: TimeInterval = 0.35
    static let palette: [ColorToken] = [.actionCoral, .accentApricot, .accentSage, .textPrimary, .accentPeach, .surfaceCard]

    func draw(in context: inout GraphicsContext, at time: TimeInterval) {
        let fade = min(1, max(0, (CelebrationOverlay.length - time) / 0.5))
        context.opacity = fade
        if kind == .fireworks {
            for (index, burst) in Self.bursts.enumerated() { drawBurst(burst, seed: index, in: &context, at: time) }
        }
        drawConfetti(count: kind == .fireworks ? 36 : 90, in: &context, at: time)
    }

    private func drawConfetti(count: Int, in context: inout GraphicsContext, at time: TimeInterval) {
        var random = PieceRandom(seed: 17)
        for index in 0..<count {
            let delay = random.next(0, 0.5)
            let fall = random.next(0.55, 0.95) * size.height
            let drift = random.next(-40, 40)
            let x0 = random.next(-0.05, 1.05) * size.width
            let y0 = random.next(-0.25, 0.05) * size.height
            let spin = random.next(-7, 7)
            let wobble = random.next(1.5, 3.5)
            let color = Self.palette[index % Self.palette.count].color
            let streamer = index % 7 == 0
            let t = time - delay
            guard t > 0 else { continue }
            let x = x0 + drift * t + sin(t * wobble * 2) * 10
            let y = y0 + fall * t * 0.62 + 120 * t * t
            guard y < size.height + 20 else { continue }
            var piece = context
            piece.translateBy(x: x, y: y)
            piece.rotate(by: .radians(spin * t + Double(index)))
            if streamer {
                var path = Path()
                path.move(to: CGPoint(x: -7, y: 0))
                path.addQuadCurve(to: CGPoint(x: 7, y: 0), control: CGPoint(x: 0, y: 9 * sin(t * 6)))
                piece.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            } else {
                let width = random.next(6, 11), height = random.next(4, 8)
                // A hand-cut quad: no two corners square.
                var path = Path()
                path.move(to: CGPoint(x: -width / 2 + random.next(-1, 1), y: -height / 2))
                path.addLine(to: CGPoint(x: width / 2, y: -height / 2 + random.next(-1.2, 1.2)))
                path.addLine(to: CGPoint(x: width / 2 + random.next(-1, 1), y: height / 2))
                path.addLine(to: CGPoint(x: -width / 2, y: height / 2 + random.next(-1.2, 1.2)))
                path.closeSubpath()
                piece.fill(path, with: .color(color))
            }
        }
    }

    private func drawBurst(
        _ burst: (time: TimeInterval, x: CGFloat, y: CGFloat, color: ColorToken), seed: Int, in context: inout GraphicsContext, at time: TimeInterval
    ) {
        let center = CGPoint(x: burst.x * size.width, y: burst.y * size.height)
        let color = burst.color.color
        let rising = time - (burst.time - Self.launch)
        if rising > 0, time < burst.time {
            // The launch: a short streak climbing to where it bursts.
            let progress = rising / Self.launch
            let y = size.height - (size.height - center.y) * progress
            var path = Path()
            path.move(to: CGPoint(x: center.x, y: y + 26))
            path.addLine(to: CGPoint(x: center.x, y: y))
            context.stroke(path, with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            return
        }
        let t = time - burst.time
        guard t > 0, t < 1.1 else { return }
        let grow = 1 - pow(1 - min(1, t / 0.6), 3)
        let alpha = t < 0.6 ? 1 : max(0, 1 - (t - 0.6) / 0.5)
        var random = PieceRandom(seed: UInt64(100 + seed))
        let rays = 14
        let radius = min(size.width, size.height) * 0.2
        var burstContext = context
        burstContext.opacity *= alpha
        for ray in 0..<rays {
            let angle = Double(ray) / Double(rays) * 2 * .pi + random.next(-0.12, 0.12)
            let reach = radius * random.next(0.75, 1.1)
            let inner = reach * (0.2 + 0.45 * grow)
            let outer = reach * grow
            let bend = random.next(-0.25, 0.25)
            let start = CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner)
            let end = CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer + 14 * t * t)
            let mid = CGPoint(x: (start.x + end.x) / 2 + cos(angle + .pi / 2) * outer * bend * 0.3, y: (start.y + end.y) / 2 + sin(angle + .pi / 2) * outer * bend * 0.3)
            var path = Path()
            path.move(to: start)
            path.addQuadCurve(to: end, control: mid)
            burstContext.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            if ray % 2 == 0 {
                let spark = CGRect(x: end.x + cos(angle) * 6 - 2.2, y: end.y + sin(angle) * 6 - 2.2, width: 4.4, height: 4.4)
                burstContext.fill(Path(ellipseIn: spark), with: .color(color))
            }
        }
    }
}

/// The same pieces every time from a seed (SplitMix64).
struct PieceRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next(_ low: Double, _ high: Double) -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return low + (high - low) * Double(value >> 11) / Double(1 << 53)
    }
}

// MARK: - Haptics

/// Our own patterns, not the stock ones (Andrew, 2026-12-02): confetti is a patter of light taps thinning out;
/// fireworks a rising buzz while each launch climbs and a pop when it bursts, then a little crackle. iOS plays
/// nothing when System Haptics are off or the device has none.
@MainActor
final class CelebrationHaptics {
    private var engine: CHHapticEngine?

    func play(_ kind: Celebration.Kind) {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = true
            try engine.start()
            let player = try engine.makePlayer(with: CHHapticPattern(events: Self.events(kind), parameterCurves: Self.curves(kind)))
            try player.start(atTime: CHHapticTimeImmediate)
            self.engine = engine
        } catch {
            engine = nil
        }
    }

    func stop() {
        engine?.stop()
        engine = nil
    }

    static func events(_ kind: Celebration.Kind) -> [CHHapticEvent] {
        switch kind {
        case .confetti:
            var random = PieceRandom(seed: 5)
            return (0..<16).map { tap in
                let time = 0.05 + pow(Double(tap) / 16, 1.6) * 1.4
                return transient(at: time, intensity: 0.55 - Double(tap) * 0.022 + random.next(-0.05, 0.05), sharpness: random.next(0.6, 0.9))
            }
        case .fireworks:
            return CelebrationPieces.bursts.flatMap { burst in
                let rise = CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.5),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.2),
                    ],
                    relativeTime: burst.time - CelebrationPieces.launch, duration: CelebrationPieces.launch
                )
                let crackle = (1...3).map { transient(at: burst.time + 0.08 * Double($0) + 0.05, intensity: 0.35, sharpness: 0.9) }
                return [rise, transient(at: burst.time, intensity: 1, sharpness: 0.75)] + crackle
            }
        }
    }

    /// Each launch's buzz rises from faint to strong (fireworks).
    static func curves(_ kind: Celebration.Kind) -> [CHHapticParameterCurve] {
        guard kind == .fireworks else { return [] }
        return CelebrationPieces.bursts.map { burst in
            CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    CHHapticParameterCurve.ControlPoint(relativeTime: 0, value: 0.15),
                    CHHapticParameterCurve.ControlPoint(relativeTime: CelebrationPieces.launch, value: 1),
                ],
                relativeTime: burst.time - CelebrationPieces.launch
            )
        }
    }

    private static func transient(at time: TimeInterval, intensity: Double, sharpness: Double) -> CHHapticEvent {
        CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(intensity)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(sharpness)),
            ],
            relativeTime: time
        )
    }
}
