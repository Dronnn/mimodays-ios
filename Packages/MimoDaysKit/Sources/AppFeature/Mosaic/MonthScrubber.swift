import Core
import DesignSystem
import SwiftUI

/// How far down the list is scrolled, 0 at the top and 1 at the very bottom. Its own object, so a scroll redraws the
/// line alone and not the list.
@MainActor @Observable
final class ScrollProgress {
    var value: CGFloat = 0
}

/// N28: a thin line along the Mosaic's trailing edge. Its knob follows the scroll smoothly, to the very bottom; drawn
/// along, it jumps month by month through the whole archive, the month and year beside the finger and each year
/// marked on the line; VoiceOver steps a month at a time.
struct MonthScrubber: View {
    /// yyyymm in the order shown.
    let months: [Int]
    let progress: ScrollProgress
    /// The month at the top of the screen; read here, so a new month redraws the line and not the list.
    let current: () -> Int?
    let jump: (Int) -> Void
    @State private var dragged: Int?

    /// Shown from this many months on: fewer scroll by hand.
    static let fewestMonths = 3
    /// Only the line's own width takes touches: within the Mosaic's margin, so a piece's edge never starts a jump.
    static let width: CGFloat = 14
    private static let thumbHeight: CGFloat = 30

    private var shownIndex: Int {
        // A refresh can take months away under the finger.
        if let dragged { return min(dragged, max(0, months.count - 1)) }
        guard let current = current() else { return 0 }
        return months.firstIndex(of: current) ?? 0
    }

    var body: some View {
        GeometryReader { proxy in
            let track = max(1, proxy.size.height - Self.thumbHeight)
            ZStack(alignment: .topTrailing) {
                Capsule()
                    .fill(ColorToken.textPrimary.color.opacity(dragged == nil ? 0.1 : 0.18))
                    .frame(width: dragged == nil ? 3 : 5)
                    .frame(maxHeight: .infinity)
                    .padding(.trailing, 4)
                Capsule()
                    .fill(ColorToken.actionCoral.color)
                    .frame(width: dragged == nil ? 5 : 7, height: Self.thumbHeight)
                    .padding(.trailing, 3)
                    .offset(y: dragged == nil ? track * min(max(progress.value, 0), 1) : y(of: shownIndex, track: track))
                if dragged != nil, let month = months[safe: shownIndex] {
                    years(track: track)
                    bubble(month)
                        .offset(x: -Self.width, y: y(of: shownIndex, track: track) + Self.thumbHeight / 2 - 18)
                }
            }
            // The month and the years stand out to the leading side, over the pieces; only the line takes touches.
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let index = Self.index(at: value.location.y - Self.thumbHeight / 2, track: track, count: months.count)
                        guard index != dragged else { return }
                        dragged = index
                        jump(months[index])
                    }
                    .onEnded { _ in dragged = nil }
            )
        }
        .frame(width: Self.width)
        .animation(.snappy(duration: 0.2), value: dragged == nil)
        .sensoryFeedback(.selection, trigger: dragged) { _, new in new != nil }
        .accessibilityElement()
        .accessibilityLabel(Text("Months", bundle: .module, comment: "N28: VoiceOver name of the line along Memories' edge that jumps month by month"))
        .accessibilityValue(Text(Self.name(months[safe: shownIndex] ?? 0)))
        .accessibilityAdjustableAction { direction in
            let index = switch direction {
            case .increment: min(months.count - 1, shownIndex + 1)
            case .decrement: max(0, shownIndex - 1)
            @unknown default: shownIndex
            }
            jump(months[index])
        }
        .accessibilityIdentifier("memories.scrubber")
    }

    private func y(of index: Int, track: CGFloat) -> CGFloat {
        months.count > 1 ? track * CGFloat(index) / CGFloat(months.count - 1) : 0
    }

    /// The month under a point of the line, the ends included.
    static func index(at y: CGFloat, track: CGFloat, count: Int) -> Int {
        guard count > 1 else { return 0 }
        let fraction = min(max(y / track, 0), 1)
        return Int((fraction * CGFloat(count - 1)).rounded())
    }

    /// Each year once, where its first month shown sits.
    private func years(track: CGFloat) -> some View {
        ForEach(Self.yearStarts(months), id: \.self) { index in
            Text(MemoriesView.monthDate(months[index]), format: Date.FormatStyle(timeZone: .gmt).year())
                .textStyle(.labelCaps)
                .fixedSize()
                .foregroundStyle(ColorToken.textSecondary.color)
                .padding(.trailing, Self.width + 4)
                .offset(y: y(of: index, track: track) + Self.thumbHeight / 2 - 7)
                .accessibilityHidden(true)
        }
    }

    /// The indexes of the months where a new year starts, the first one included.
    static func yearStarts(_ months: [Int]) -> [Int] {
        months.indices.filter { $0 == 0 || months[$0] / 100 != months[$0 - 1] / 100 }
    }

    /// "November 2025".
    static func name(_ month: Int) -> String {
        MemoriesView.monthDate(month).formatted(Date.FormatStyle(locale: AppLanguage.shared.locale, timeZone: .gmt).month(.wide).year())
    }

    private func bubble(_ month: Int) -> some View {
        Text(Self.name(month))
            .textStyle(.reviewChip)
            .foregroundStyle(ColorToken.textPrimary.color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(ReviewChipBlob().fill(ColorToken.surfaceCard.color).shadow(color: ColorToken.textPrimary.color.opacity(0.14), radius: 6, y: 3))
            .accessibilityHidden(true)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
