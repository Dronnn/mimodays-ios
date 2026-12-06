import ActivityKit
import DesignSystem
import SwiftUI
import WidgetKit

/// N14.5 (§X9 LA01-LA04): a surprise that is open, on the Lock Screen and in the Dynamic Island. Nothing from the
/// archive: safe with App Lock and the vault.
public struct SurpriseActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        /// When the surprise comes and when it can no longer be caught.
        public var start: Date
        public var end: Date

        public init(start: Date, end: Date) {
            self.start = start
            self.end = end
        }
    }

    public var promptID: UUID
    /// The language MimoDays shows.
    public var language: String

    public init(promptID: UUID, language: String) {
        self.promptID = promptID
        self.language = language
    }
}

public extension WidgetLink {
    /// The camera for this surprise, as its notification opens it.
    static func surprise(_ promptID: UUID) -> URL { URL(string: "mimodays://capture?prompt=\(promptID.uuidString)")! }
}

public extension WidgetText {
    static var surprise: LocalizedStringResource { resource("Surprise") }
    static var surpriseInvitation: LocalizedStringResource { resource("Capture what's around you, just as it is") }
}

private enum SurpriseStyle {
    static let title = TextStyle(.heading, size: 22, weight: 600, relativeTo: .title3, maximumScale: 1.2)
    static let invitation = TextStyle(.body, size: 14, weight: 500, relativeTo: .subheadline, maximumScale: 1.2)
    static let left = TextStyle(.body, size: 13, weight: 500, relativeTo: .footnote, maximumScale: 1.2)
    static let button = TextStyle(.body, size: 16, weight: 800, relativeTo: .headline, maximumScale: 1.2)
    static let coral = Color(hex: 0xEE6C43)
    static let cream = Color(hex: 0xFAF4EE)
    static let ink = Color(hex: 0x1E1418)
    static let secondary = Color(hex: 0x725C61)
    static let track = Color(hex: 0xEAD9CC)
}

/// The coral tile with the sparkle.
public struct SurpriseMark: View {
    let size: CGFloat

    public init(size: CGFloat) {
        self.size = size
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(SurpriseStyle.coral)
            .frame(width: size, height: size)
            .overlay {
                Icon.glyphSparkle.image.resizable().scaledToFit()
                    .foregroundStyle(.white)
                    .padding(size * 0.22)
            }
            .accessibilityHidden(true)
    }
}

/// The minutes left, counting down by themselves.
public struct SurpriseTimeLeft: View {
    let state: SurpriseActivityAttributes.ContentState
    let size: CGFloat
    /// Snapshots: the time left the clock stands still at.
    let frozenLeft: TimeInterval?

    public init(_ state: SurpriseActivityAttributes.ContentState, size: CGFloat, frozenLeft: TimeInterval? = nil) {
        self.state = state
        self.size = size
        self.frozenLeft = frozenLeft
    }

    public var body: some View {
        // A paused countdown shows the time from its start to the pause.
        Text(timerInterval: state.start...max(state.end, state.start), pauseTime: frozenLeft.map { state.start.addingTimeInterval($0) }, countsDown: true)
            .font(.system(size: size, weight: .bold).monospacedDigit())
            .foregroundStyle(SurpriseStyle.coral)
            .multilineTextAlignment(.trailing)
    }
}

/// LA01 on the Lock Screen and LA03, the Dynamic Island held open: the minutes left, a bar that empties and Open the
/// camera. Out of time it says no more than its name.
public struct SurpriseActivityView: View {
    let attributes: SurpriseActivityAttributes
    let state: SurpriseActivityAttributes.ContentState
    let isStale: Bool
    /// LA03: light words on the island's black.
    let onDark: Bool
    /// Snapshots: the time left the clock stands still at.
    let frozenLeft: TimeInterval?

    public init(
        attributes: SurpriseActivityAttributes, state: SurpriseActivityAttributes.ContentState, isStale: Bool, onDark: Bool = false,
        frozenLeft: TimeInterval? = nil
    ) {
        self.attributes = attributes
        self.state = state
        self.isStale = isStale
        self.onDark = onDark
        self.frozenLeft = frozenLeft
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        SurpriseMark(size: 30)
                        Text(WidgetText.surprise)
                            .textStyle(SurpriseStyle.title)
                            .foregroundStyle(onDark ? .white : SurpriseStyle.ink)
                    }
                    Text(WidgetText.surpriseInvitation)
                        .textStyle(SurpriseStyle.invitation)
                        .foregroundStyle(onDark ? Color(hex: 0xC8B8BD) : SurpriseStyle.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                if !isStale {
                    VStack(alignment: .trailing, spacing: 0) {
                        SurpriseTimeLeft(state, size: 34, frozenLeft: frozenLeft).frame(maxWidth: 110, alignment: .trailing)
                        Text("left", bundle: .module, comment: "Live Activity (LA01): under the minutes left to catch a surprise, e.g. '12:47 left'")
                            .textStyle(SurpriseStyle.left)
                            .foregroundStyle(onDark ? Color(hex: 0xC8B8BD) : SurpriseStyle.secondary)
                    }
                }
            }
            if !isStale {
                bar
                .progressViewStyle(.linear)
                .tint(SurpriseStyle.coral)
                .background(onDark ? Color(hex: 0x3A2A30) : SurpriseStyle.track, in: Capsule())
                .padding(.top, 14)
                Link(destination: WidgetLink.surprise(attributes.promptID)) {
                    Text("Open the camera", bundle: .module, comment: "Live Activity (LA01/LA03): the button into the camera for the surprise")
                        .textStyle(SurpriseStyle.button)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(SurpriseStyle.coral, in: Capsule())
                }
                .padding(.top, 14)
            }
        }
        .widgetLanguage(attributes.language)
    }
}

private extension SurpriseActivityView {
    @ViewBuilder
    var bar: some View {
        let range = state.start...max(state.end, state.start)
        if let frozenLeft {
            let total = range.upperBound.timeIntervalSince(range.lowerBound)
            ProgressView(value: total > 0 ? min(max(frozenLeft / total, 0), 1) : 0)
        } else {
            ProgressView(timerInterval: range, countsDown: true) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
        }
    }
}

public extension SurpriseActivityView {
    /// LA01's card colour on the Lock Screen.
    static let background = SurpriseStyle.cream
}
