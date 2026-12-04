import SwiftUI

/// `List card`: rows on the cream card, 22 pt corners.
public struct DataCard<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) { content }
            .background(ColorToken.surfaceCard.color, in: HandCutCard())
    }
}

/// The plum hairline between a card's rows, from `leading` to the card's right edge.
public struct DataSeparator: View {
    public var leading: CGFloat = 16

    public init(leading: CGFloat = 16) {
        self.leading = leading
    }

    public var body: some View {
        ColorToken.separator.color.frame(height: 1).padding(.leading, leading)
    }
}

/// A row's 16/700 title over its 13.5/500 line.
public struct DataRowLabel: View {
    public let title: Text
    public var detail: Text?
    public var detailColor = ColorToken.textSecondary
    public var titleColor = ColorToken.textPrimary

    public init(title: Text, detail: Text? = nil, detailColor: ColorToken = .textSecondary, titleColor: ColorToken = .textPrimary) {
        self.title = title
        self.detail = detail
        self.detailColor = detailColor
        self.titleColor = titleColor
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            title.textStyle(.rowTitle).foregroundStyle(titleColor.color)
            if let detail {
                detail.textStyle(.meta).foregroundStyle(detailColor.color)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A title, its line under it, and a coral switch (E01-E03, E05).
public struct DataToggleRow: View {
    public let title: Text
    public var detail: Text?
    @Binding var isOn: Bool

    public init(title: Text, detail: Text? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    public var body: some View {
        Toggle(isOn: $isOn) { DataRowLabel(title: title, detail: detail) }
            .tint(ColorToken.actionCoral.color)
            .padding(.horizontal, 16)
            .padding(.vertical, detail == nil ? 8 : 10)
            .frame(minHeight: 52)
    }
}
