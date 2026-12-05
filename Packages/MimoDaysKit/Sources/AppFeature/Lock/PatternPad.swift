import Core
import DesignSystem
import SwiftUI

/// N27 §H0c "Pattern / Pad": the dots on a hand-cut card, drawn over with one finger. The dots and the line wander
/// a hair off true, too little to see as wobble, so they look drawn rather than ruled (Andrew, 2026-12-05).
/// A straight move takes the dots it passes over. When the finger lifts, `drawn` says how it went: accepted lines
/// clear, a rejected one turns red, shakes and fades.
struct PatternPad: View {
    enum Outcome {
        case accepted
        case rejected
    }

    let grid: Int
    /// False while the pad waits after too many wrong tries: the dots dim and nothing draws.
    var isEnabled = true
    let drawn: ([Int]) -> Outcome

    @State private var dots: [Int]
    @State private var finger: CGPoint?
    @State private var isWrong = false
    @State private var shake = 0
    @State private var fade = 1.0

    /// `shown`: a line already there, for snapshots.
    init(grid: Int, isEnabled: Bool = true, shown: [Int] = [], drawn: @escaping ([Int]) -> Outcome) {
        self.grid = grid
        self.isEnabled = isEnabled
        self.drawn = drawn
        _dots = State(initialValue: shown)
    }

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let layout = Layout(grid: grid, side: side)
            ZStack {
                Canvas { context, _ in drawDots(in: &context, layout: layout) }
                // The line on its own layer, so a wrong one fades as a whole.
                Canvas { context, _ in drawLine(in: &context, layout: layout) }
                    .opacity(fade)
            }
            .frame(width: side, height: side)
            .background(HandCutCard(cornerRadius: 26, wobble: 2.5).fill(ColorToken.surfaceCard.color))
            .overlay(HandCutCard(cornerRadius: 26, wobble: 2.5).stroke(ColorToken.mosaicFrame.color, lineWidth: 5))
            .contentShape(Rectangle())
            .gesture(drag(layout), isEnabled: isEnabled)
            .keyframeAnimator(initialValue: 0.0, trigger: shake) { pad, offset in
                pad.offset(x: offset)
            } keyframes: { _ in
                KeyframeTrack {
                    for offset in [-10.0, 9, -7, 5, -3, 0] { SpringKeyframe(offset, duration: 0.06) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .sensoryFeedback(.selection, trigger: dots.count) { old, new in new > old }
        .sensoryFeedback(.error, trigger: shake)
        .accessibilityElement()
        .accessibilityLabel(Text("Pattern", bundle: .module, comment: "N27: VoiceOver name of the grid of dots the pattern is drawn on"))
        .accessibilityHint(Text("Draw your pattern with one finger", bundle: .module, comment: "N27: VoiceOver hint on the pattern's dots"))
        .accessibilityIdentifier("pattern.pad")
    }

    // MARK: Drawing

    private func drawDots(in context: inout GraphicsContext, layout: Layout) {
        for index in 0..<(grid * grid) {
            context.fill(
                layout.dot(layout.center(index), radius: layout.dotRadius, seed: index &+ 7),
                with: .color(ColorToken.textPrimary.color.opacity(isEnabled ? 0.32 : 0.16))
            )
        }
    }

    private func drawLine(in context: inout GraphicsContext, layout: Layout) {
        guard !dots.isEmpty else { return }
        let color = isWrong ? ColorToken.textDestructive.color : ColorToken.actionCoral.color
        var line = Path()
        line.move(to: layout.center(dots[0]))
        for index in dots.indices.dropFirst() {
            let (from, to) = (layout.center(dots[index - 1]), layout.center(dots[index]))
            line.addQuadCurve(to: to, control: layout.bend(from, to, seed: dots[index - 1] &* 31 &+ dots[index]))
        }
        if let finger, isEnabled, !isWrong { line.addLine(to: finger) }
        context.stroke(line, with: .color(color.opacity(0.85)), style: StrokeStyle(lineWidth: layout.lineWidth, lineCap: .round, lineJoin: .round))
        for index in dots {
            let center = layout.center(index)
            context.fill(layout.dot(center, radius: layout.dotRadius * 2.3, seed: index &+ 99), with: .color(color.opacity(0.18)))
            context.fill(layout.dot(center, radius: layout.dotRadius + 1.5, seed: index &+ 7), with: .color(color))
        }
    }

    private func drag(_ layout: Layout) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if isWrong { clear() }
                finger = value.location
                guard let hit = layout.dot(at: value.location), !dots.contains(hit) else { return }
                if let last = dots.last {
                    dots += Pattern.between(last, hit, grid: grid).filter { !dots.contains($0) }
                }
                dots.append(hit)
            }
            .onEnded { _ in
                finger = nil
                guard !dots.isEmpty else { return }
                switch drawn(dots) {
                case .accepted:
                    clear()
                case .rejected:
                    isWrong = true
                    shake += 1
                    withAnimation(.easeIn(duration: 0.5).delay(0.6)) { fade = 0 } completion: {
                        if isWrong { clear() }
                    }
                }
            }
    }

    private func clear() {
        dots = []
        isWrong = false
        fade = 1
    }

    // MARK: Layout

    /// Where the dots sit on a pad of a given side, the same every time for that grid and side.
    struct Layout {
        let grid: Int
        let side: CGFloat

        private var scale: CGFloat { side / 300 }
        private var margin: CGFloat { side * 0.16 }
        private var step: CGFloat { (side - 2 * margin) / CGFloat(max(grid - 1, 1)) }
        var dotRadius: CGFloat { CGFloat(grid == 3 ? 7 : grid == 4 ? 6 : 5) * scale }
        var lineWidth: CGFloat { CGFloat(grid == 3 ? 7 : 6) * scale }

        func center(_ index: Int) -> CGPoint {
            var random = SeededRandomNumberGenerator(seed: UInt64(index &* 2_654_435_761 &+ grid))
            let jitter = { CGFloat(Double.random(in: -1...1, using: &random)) * scale }
            return CGPoint(
                x: margin + CGFloat(index % grid) * step + jitter(),
                y: margin + CGFloat(index / grid) * step + jitter()
            )
        }

        /// The dot under a point, within a little more than a third of the way to the next one.
        func dot(at point: CGPoint) -> Int? {
            (0..<(grid * grid)).first { index in
                let center = center(index)
                return hypot(point.x - center.x, point.y - center.y) <= step * 0.38
            }
        }

        /// A round dot pushed a few percent in and out at eight points.
        func dot(_ center: CGPoint, radius: CGFloat, seed: Int) -> Path {
            var random = SeededRandomNumberGenerator(seed: UInt64(truncatingIfNeeded: seed &* 40_503 &+ grid))
            let points = (0..<8).map { step -> CGPoint in
                let angle = CGFloat(step) / 8 * 2 * .pi
                let length = radius * (1 + CGFloat(Double.random(in: -0.06...0.06, using: &random)))
                return CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
            }
            func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            var path = Path()
            path.move(to: middle(points[7], points[0]))
            for index in points.indices {
                path.addQuadCurve(to: middle(points[index], points[(index + 1) % 8]), control: points[index])
            }
            path.closeSubpath()
            return path
        }

        /// The control point bending a segment a hair to one side: at most about 2 points, less on short ones.
        func bend(_ from: CGPoint, _ to: CGPoint, seed: Int) -> CGPoint {
            var random = SeededRandomNumberGenerator(seed: UInt64(truncatingIfNeeded: seed &* 7 &+ 3))
            let (dx, dy) = (to.x - from.x, to.y - from.y)
            let length = max(hypot(dx, dy), 1)
            let push = CGFloat(Double.random(in: -1...1, using: &random)) * min(2.2 * scale, length * 0.02)
            return CGPoint(x: (from.x + to.x) / 2 - dy / length * push, y: (from.y + to.y) / 2 + dx / length * push)
        }
    }
}
