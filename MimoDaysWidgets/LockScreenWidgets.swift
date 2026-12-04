import SwiftUI
import WidgetFeature
import WidgetKit

/// N14.4 LS01: Catch on the Lock Screen, a round button into the camera.
struct CatchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Catch", provider: CatchProvider()) { _ in
            CatchCircularView().containerBackground(for: .widget) {}
        }
        .configurationDisplayName(Text(WidgetText.catchMoment))
        .description(Text(WidgetText.catchDescription))
        .supportedFamilies([.accessoryCircular])
    }
}

struct CatchEntry: TimelineEntry {
    let date: Date
}

/// Nothing changes: one entry.
struct CatchProvider: TimelineProvider {
    func placeholder(in context: Context) -> CatchEntry { CatchEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (CatchEntry) -> Void) { completion(CatchEntry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CatchEntry>) -> Void) {
        completion(Timeline(entries: [CatchEntry(date: .now)], policy: .never))
    }
}

/// N14.4 LS01/LS03: this month's moments on the Lock Screen; under App Lock only that it's on.
struct ThisMonthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ThisMonth", provider: ThisMonthProvider()) { entry in
            let calendar = Calendar.current
            ThisMonthRectangularView(content: WidgetContent.thisMonth(entry.payload, today: WidgetContent.dayKey(entry.date, calendar: calendar)))
                .widgetLanguage(entry.payload?.language ?? Locale.current.language.languageCode?.identifier ?? "en")
                .containerBackground(for: .widget) {}
        }
        .configurationDisplayName(Text(WidgetText.thisMonth))
        .description(Text(WidgetText.thisMonthDescription))
        .supportedFamilies([.accessoryRectangular])
    }
}

struct ThisMonthEntry: TimelineEntry {
    let date: Date
    let payload: WidgetPayload?
}

/// The app writes when it goes to the background; the count starts again on the 1st.
struct ThisMonthProvider: TimelineProvider {
    func placeholder(in context: Context) -> ThisMonthEntry { ThisMonthEntry(date: .now, payload: nil) }

    func getSnapshot(in context: Context, completion: @escaping (ThisMonthEntry) -> Void) {
        completion(ThisMonthEntry(date: .now, payload: context.isPreview ? nil : WidgetShelf.shared?.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ThisMonthEntry>) -> Void) {
        let payload = WidgetShelf.shared?.read()
        let calendar = Calendar.current
        let nextMonth = calendar.dateInterval(of: .month, for: .now).map(\.end)
        let entries = [ThisMonthEntry(date: .now, payload: payload)] + (nextMonth.map { [ThisMonthEntry(date: $0, payload: payload)] } ?? [])
        completion(Timeline(entries: entries, policy: .never))
    }
}
