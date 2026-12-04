import SwiftUI

/// `Badge / Video`: a play triangle and the length on a dark capsule - tiles and Day cards.
public struct VideoBadge: View {
    public let duration: Double

    public init(duration: Double) {
        self.duration = duration
    }

    public var body: some View {
        HStack(spacing: 3) {
            // The asset has room around the triangle: drawn 14.7 pt so the triangle itself is 7.2 x 8.8.
            Icon.glyphPlay.image
                .resizable()
                .frame(width: 14.7, height: 14.7)
                .offset(x: -1.2)
                .frame(width: 9, height: 10)
            Text(Duration.seconds(duration.rounded()), format: .time(pattern: .minuteSecond))
                .textStyle(.tileBadge)
        }
        .foregroundStyle(.white)
        .padding(.leading, 9)
        .padding(.trailing, 8)
        .frame(height: 22)
        .background(Capsule().fill(ColorToken.mediaScrim.color))
    }
}

/// P8.6: "LIVE" over a Live Photo's tile or card; said as "Live Photo".
public struct LiveBadge: View {
    /// What VoiceOver says: "Live Photo", in the caller's strings.
    public let label: Text

    public init(label: Text) {
        self.label = label
    }

    public var body: some View {
        HStack(spacing: 4) {
            Circle()
                .strokeBorder(.white, style: StrokeStyle(lineWidth: 1.4, dash: [1.6, 1.4]))
                .frame(width: 11, height: 11)
            Text(verbatim: "LIVE")
                .textStyle(.tileBadge)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(Capsule().fill(ColorToken.mediaScrim.color))
        .accessibilityElement()
        .accessibilityLabel(label)
    }
}
