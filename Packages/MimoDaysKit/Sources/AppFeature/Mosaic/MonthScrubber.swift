import Core
import DesignSystem
import SwiftUI

/// N28: the months' index along Memories' trailing edge, as Contacts has its letters (Andrew, 2026-12-05): a column of
/// years and months that stays still while the list scrolls. A finger held on it and drawn along jumps month by month,
/// with a tick, the month and year beside the finger; VoiceOver steps a month at a time.
struct MonthScrubber: View {
    /// yyyymm in the order shown.
    let months: [Int]
    /// The month at the top of the screen; read here, so a new month redraws the index and not the list.
    let current: () -> Int?
    let jump: (Int) -> Void
    @State private var dragged: Int?
    @State private var dragLocation: CGFloat = 0

    /// Shown from this many months on: fewer scroll by hand.
    static let fewestMonths = 3
    /// The column's width: room for "2026" and a short month; touches land only here.
    static let width: CGFloat = 36
    /// One line of the index.
    static let rowHeight: CGFloat = 17

    /// One line: a year where the year changes, otherwise a month; or a dot standing for months left out.
    struct Entry: Hashable {
        enum Kind: Hashable { case year, month, dot }
        let index: Int
        let kind: Kind
    }

    var body: some View {
        GeometryReader { proxy in
            let entries = Self.entries(months, rows: Int(proxy.size.height / Self.rowHeight))
            let height = CGFloat(entries.count) * Self.rowHeight
            let top = (proxy.size.height - height) / 2
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 0) {
                    ForEach(entries, id: \.self) { entry in
                        label(entry)
                            .frame(width: Self.width - 6, height: Self.rowHeight)
                    }
                }
                .padding(.vertical, 6)
                // Over the pieces, on a card of its own: hand-cut, as every card in the app.
                .background(
                    ReviewChipBlob()
                        .fill(ColorToken.surfaceCard.color.opacity(0.92))
                        .shadow(color: ColorToken.textPrimary.color.opacity(0.14), radius: 4, y: 2)
                )
                .padding(.trailing, 3)
                .offset(y: top - 6)
                if let dragged, let month = months[safe: dragged] {
                    bubble(month)
                        .offset(x: -Self.width - 8, y: min(max(0, dragLocation - 18), proxy.size.height - 36))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragLocation = value.location.y
                        let index = Self.month(at: value.location.y - top, entries: entries, count: months.count)
                        guard index != dragged else { return }
                        dragged = index
                        jump(months[index])
                    }
                    .onEnded { _ in dragged = nil }
            )
        }
        .frame(width: Self.width)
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

    private var shownIndex: Int {
        if let dragged { return min(dragged, max(0, months.count - 1)) }
        guard let current = current() else { return 0 }
        return months.firstIndex(of: current) ?? 0
    }

    @ViewBuilder
    private func label(_ entry: Entry) -> some View {
        let isOn = entry.index == dragged
        switch entry.kind {
        case .dot:
            Circle()
                .fill(ColorToken.textSecondary.color.opacity(0.6))
                .frame(width: 3, height: 3)
        case .year, .month:
            Text(entry.kind == .year ? Self.year(months[entry.index]) : Self.shortMonth(months[entry.index]))
                .font(.system(size: entry.kind == .year ? 10 : 10.5, weight: entry.kind == .year ? .heavy : .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(entry.kind == .year || isOn ? ColorToken.actionCoral.color : ColorToken.textSecondary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityHidden(true)
        }
    }

    /// The lines that fit `rows`: every month, a year where it changes; with too many, the years and as many evenly
    /// spread months as fit between them, dots where months are left out.
    static func entries(_ months: [Int], rows: Int) -> [Entry] {
        guard !months.isEmpty, rows > 0 else { return [] }
        let starts = Set(yearStarts(months))
        if months.count <= rows {
            return months.indices.map { Entry(index: $0, kind: starts.contains($0) ? .year : .month) }
        }
        let years = yearStarts(months)
        guard years.count < rows else {
            // Even the years don't all fit: every few years.
            let step = Int((Double(years.count) / Double(rows)).rounded(.up))
            return stride(from: 0, to: years.count, by: step).map { Entry(index: years[$0], kind: .year) }
        }
        // Lines left for what lies between the years, shared by how many months each year has.
        let spare = rows - years.count
        var entries: [Entry] = []
        for (n, start) in years.enumerated() {
            entries.append(Entry(index: start, kind: .year))
            let end = n + 1 < years.count ? years[n + 1] : months.count
            let inside = end - start - 1
            guard inside > 0 else { continue }
            let share = min(inside, Int((Double(spare) * Double(inside) / Double(months.count - years.count)).rounded(.down)))
            guard share > 0 else { continue }
            for k in 1...share {
                let index = start + Int((Double(k) * Double(inside + 1) / Double(share + 1)).rounded())
                entries.append(Entry(index: min(index, end - 1), kind: share < inside ? .dot : .month))
            }
        }
        return entries
    }

    /// The month under a point of the column: the line's own month, and between two lines the months between them in
    /// turn, so a finger drawn along steps through every month.
    static func month(at y: CGFloat, entries: [Entry], count: Int) -> Int {
        guard let first = entries.first, let last = entries.last, count > 0 else { return 0 }
        let position = y / rowHeight - 0.5
        guard position > 0 else { return first.index }
        let row = Int(position)
        guard row + 1 < entries.count else { return last.index }
        let from = entries[row].index
        let to = entries[row + 1].index
        let fraction = position - CGFloat(row)
        return min(count - 1, from + Int((CGFloat(to - from) * fraction).rounded()))
    }

    /// The indexes of the months where a new year starts, the first one included.
    static func yearStarts(_ months: [Int]) -> [Int] {
        months.indices.filter { $0 == 0 || months[$0] / 100 != months[$0 - 1] / 100 }
    }

    /// "November 2025".
    static func name(_ month: Int) -> String {
        MemoriesView.monthDate(month).formatted(Date.FormatStyle(locale: AppLanguage.shared.locale, timeZone: .gmt).month(.wide).year())
    }

    /// "Nov", without a dot.
    static func shortMonth(_ month: Int) -> String {
        MemoriesView.monthDate(month).formatted(Date.FormatStyle(locale: AppLanguage.shared.locale, timeZone: .gmt).month(.abbreviated))
            .replacingOccurrences(of: ".", with: "")
    }

    static func year(_ month: Int) -> String {
        String(month / 100)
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
