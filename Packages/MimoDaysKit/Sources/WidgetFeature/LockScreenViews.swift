import SwiftUI
import WidgetKit

// N14.4 LS01-LS03: the Lock Screen's MimoDays widgets. iOS tints them; they hold no picture, and under App Lock
// nothing of the archive.

/// Circular: Catch, the camera.
public struct CatchCircularView: View {
    public init() {}

    public var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 2) {
                Image(systemName: "camera")
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Catch", bundle: .module, comment: "N14.4: the Lock Screen's round widget, opens the camera")
                    .font(.system(size: 11, weight: .semibold))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
            .padding(4)
        }
        .widgetURL(WidgetLink.camera)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Catch a moment", bundle: .module))
    }
}

/// Rectangular: this month's moments; App Lock says only that it's on.
public struct ThisMonthRectangularView: View {
    let content: WidgetContent.ThisMonth

    public init(content: WidgetContent.ThisMonth) {
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "MIMODAYS")
                .font(.system(size: 11, weight: .bold))
                .tracking(0.6)
                .widgetAccentable()
            switch content {
            case let .moments(count) where count > 0:
                Text("\(count) moments", bundle: .module)
                    .font(.system(size: 17, weight: .bold))
                    .privacySensitive()
                Text("this month", bundle: .module, comment: "N14.4: under the count of moments on the Lock Screen")
                    .font(.system(size: 13))
            case .locked:
                Text("Catch a moment", bundle: .module).font(.system(size: 17, weight: .bold))
                Text("App Lock is on", bundle: .module, comment: "N14.4: the Lock Screen widget under App Lock").font(.system(size: 13))
            default:
                Text("Catch a moment", bundle: .module).font(.system(size: 17, weight: .bold))
                Text("none yet this month", bundle: .module, comment: "N14.4: the Lock Screen widget with no moments this month").font(.system(size: 13))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(WidgetLink.app)
        .accessibilityElement(children: .combine)
    }
}

/// Inline, over the clock: "Sat 21 ✳ 3 on this day", or a moment from before; otherwise the date, as iOS writes it.
public struct InlineView: View {
    let content: WidgetContent.Inline
    let date: Date
    @Environment(\.locale) private var locale

    public init(content: WidgetContent.Inline, date: Date) {
        self.content = content
        self.date = date
    }

    public var body: some View {
        let short = date.formatted(.dateTime.weekday(.abbreviated).day().locale(locale))
        switch content {
        case .date:
            Text(date, format: .dateTime.weekday(.wide).month(.wide).day())
        case let .onThisDay(count):
            Text(verbatim: "\(short) \(Self.star) \(onThisDay(count))")
                .privacySensitive()
        case let .before(memory, today):
            Text(verbatim: "\(short) \(Self.star) \(WidgetAgo.text(memory, today: today, locale: locale, withPlace: true))")
                .privacySensitive()
        }
    }
}

extension InlineView {
    /// The MimoDays star as text, never the emoji.
    static let star = "\u{2733}\u{FE0E}"

    /// In the widget's language, not the iPhone's.
    private func onThisDay(_ count: Int) -> String {
        var words = LocalizedStringResource(
            "\(count) on this day", bundle: .atURL(Bundle.module.bundleURL), comment: "N14.4: Lock Screen line over the clock: moments on this day in earlier years"
        )
        words.locale = locale
        return String(localized: words)
    }
}

/// "a week ago · Paris": iOS's own words for how long ago, in the widget's language.
public enum WidgetAgo {
    public static func text(_ memory: WidgetPayload.Memory, today: Int, locale: Locale, withPlace: Bool) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        let calendar = Calendar.current
        let when = formatter.localizedString(for: WidgetContent.date(ofDay: memory.day, calendar: calendar), relativeTo: WidgetContent.date(ofDay: today, calendar: calendar))
        guard withPlace, let place = memory.place else { return when }
        return "\(when) · \(place)"
    }
}
