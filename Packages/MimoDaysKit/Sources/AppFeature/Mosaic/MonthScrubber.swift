import Core
import DesignSystem
import SwiftUI

/// How far down Memories' months the list is, 0 at the top and 1 at the very bottom, and the month at the top. Its
/// own object, so a scroll redraws the date tab alone and not the list.
///
/// Worked out from the block of days across the top edge and how far through it the list is, never from the list's
/// whole height: a lazy list only guesses the height of what it hasn't shown, and each new guess made the old line's
/// knob jump (B4).
@MainActor @Observable
final class ScrollProgress {
    private(set) var value: CGFloat = 0
    /// yyyymm at the top of the screen.
    private(set) var month: Int?
    /// yyyymm in the order shown.
    @ObservationIgnored var months: [Int] = []
    /// Each block row shown (yyyymm * blocksPerMonth + block), where it is in the visible area, and its month's block count.
    @ObservationIgnored private var rows: [Int: (frame: CGRect, blocks: Int)] = [:]
    @ObservationIgnored private var toBottom: CGFloat = .infinity
    /// More blocks than a month can hold: a row's id is its month and its block.
    static let blocksPerMonth = 100_000
    @ObservationIgnored private var visible: CGFloat = 1

    func row(_ id: Int, blocks: Int, at frame: CGRect?) {
        rows[id] = frame.map { ($0, max(1, blocks)) }
        update()
    }

    func scrolled(toBottom: CGFloat, visible: CGFloat) {
        self.toBottom = toBottom
        self.visible = max(visible, 1)
        update()
    }

    private func update() {
        guard !months.isEmpty else { return }
        // The row across the top edge, or the last one above it.
        let above = rows.filter { $0.value.frame.minY <= 0 }
        var position: CGFloat = 0
        var top = months.first
        if let (id, row) = above.max(by: { $0.value.frame.minY < $1.value.frame.minY }), let index = months.firstIndex(of: id / Self.blocksPerMonth) {
            let through = row.frame.height > 0 ? min(1, -row.frame.minY / row.frame.height) : 1
            position = CGFloat(index) + (CGFloat(id % Self.blocksPerMonth) + through) / CGFloat(row.blocks)
            top = id / Self.blocksPerMonth
        }
        var progress = min(1, position / CGFloat(months.count))
        // The last screen of scrolling takes the tab the rest of the way: the last months never reach the top.
        if toBottom < visible {
            progress += (1 - progress) * (1 - max(0, toBottom) / visible)
        }
        let rounded = (min(max(progress, 0), 1) * 1000).rounded() / 1000
        if rounded != value { value = rounded }
        if top != month { month = top }
    }
}

extension EnvironmentValues {
    /// Where Memories' block rows report their place for the date tab; nil elsewhere.
    @Entry var monthProgress: ScrollProgress?
}

/// N28 (§X8 C, Andrew 2026-12-05): a date tab at Memories' trailing edge, always shown, going down as the list
/// scrolls and naming the month at the top. Held and drawn up or down, it turns coral, names the month in full and
/// jumps month by month with a tick; VoiceOver steps a month at a time.
struct MonthScrubber: View {
    /// yyyymm in the order shown.
    let months: [Int]
    let progress: ScrollProgress
    let jump: (Int) -> Void
    /// The finger's place along the edge while the tab is held.
    @State private var held: CGFloat?
    @State private var dragged: Int?

    /// Shown from this many months on: fewer scroll by hand.
    static let fewestMonths = 3
    /// The column the tab moves in: wide enough for the held tab's month.
    static let width: CGFloat = 190
    private static let restHeight: CGFloat = 30
    private static let heldHeight: CGFloat = 40

    var body: some View {
        GeometryReader { proxy in
            let height = held == nil ? Self.restHeight : Self.heldHeight
            let track = max(1, proxy.size.height - height)
            let y = held.map { min(max(0, $0 - height / 2), track) } ?? track * progress.value
            tab
                .frame(height: height)
                .offset(x: 6)
                .frame(width: proxy.size.width, alignment: .trailing)
                .offset(y: y)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                        .onChanged { value in
                            held = value.location.y
                            let index = Self.month(at: value.location.y - height / 2, track: track, count: months.count)
                            guard index != dragged else { return }
                            dragged = index
                            jump(months[index])
                        }
                        .onEnded { _ in
                            held = nil
                            dragged = nil
                        }
                )
        }
        .coordinateSpace(.named(Self.space))
        .frame(width: Self.width)
        .animation(.snappy(duration: 0.2), value: held == nil)
        .sensoryFeedback(.selection, trigger: dragged) { _, new in new != nil }
        .accessibilityElement()
        .accessibilityLabel(Text("Months", bundle: .module, comment: "N28: VoiceOver name of the line along Memories' edge that jumps month by month"))
        .accessibilityValue(Text(Self.name(shown ?? 0)))
        .accessibilityAdjustableAction { direction in
            let index = months.firstIndex(of: shown ?? 0) ?? 0
            let next = switch direction {
            case .increment: min(months.count - 1, index + 1)
            case .decrement: max(0, index - 1)
            @unknown default: index
            }
            jump(months[next])
        }
        .accessibilityIdentifier("memories.scrubber")
    }

    private static let space = "memories.scrubber.track"

    /// The month the tab names: the finger's while held, otherwise the one at the top of the screen.
    private var shown: Int? {
        dragged.flatMap { months.indices.contains($0) ? months[$0] : nil } ?? progress.month ?? months.first
    }

    private var tab: some View {
        let isHeld = held != nil
        return HStack(spacing: 8) {
            Text(isHeld ? Self.name(shown ?? 0) : Self.short(shown ?? 0))
                .font(.system(size: isHeld ? 14 : 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
            // The grip: two short lines at the tab's inner end.
            HStack(spacing: 2.5) {
                Capsule().frame(width: 1.6, height: isHeld ? 14 : 10)
                Capsule().frame(width: 1.6, height: isHeld ? 14 : 10)
            }
            .opacity(0.8)
        }
        .foregroundStyle(isHeld ? ColorToken.surfaceCard.color : ColorToken.textPrimary.color)
        .padding(.leading, 13)
        .padding(.trailing, 15)
        .frame(maxHeight: .infinity)
        .background(
            HandCutCard(cornerRadius: 12, wobble: 1.4)
                .fill(isHeld ? ColorToken.actionCoral.color : ColorToken.surfaceCard.color)
                .shadow(color: ColorToken.textPrimary.color.opacity(0.16), radius: 6, y: 3)
        )
        .contentShape(HandCutCard(cornerRadius: 12, wobble: 1.4))
    }

    /// The month under the tab's top at `y` along a track `track` long: the months shared out evenly, the ends
    /// included.
    static func month(at y: CGFloat, track: CGFloat, count: Int) -> Int {
        guard count > 1 else { return 0 }
        let fraction = min(max(y / track, 0), 1)
        return Int((fraction * CGFloat(count - 1)).rounded())
    }

    /// "November 2025".
    static func name(_ month: Int) -> String {
        MemoriesView.monthDate(month).formatted(Date.FormatStyle(locale: AppLanguage.shared.locale, timeZone: .gmt).month(.wide).year())
    }

    /// "Nov 2025".
    static func short(_ month: Int) -> String {
        MemoriesView.monthDate(month).formatted(Date.FormatStyle(locale: AppLanguage.shared.locale, timeZone: .gmt).month(.abbreviated).year())
    }
}
