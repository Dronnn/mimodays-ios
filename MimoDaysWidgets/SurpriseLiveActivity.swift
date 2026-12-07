import ActivityKit
import SwiftUI
import WidgetFeature
import WidgetKit

/// N14.5 (§X9): an open surprise on the Lock Screen (LA01) and in the Dynamic Island (LA02, LA03).
struct SurpriseLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SurpriseActivityAttributes.self) { context in
            SurpriseActivityView(attributes: context.attributes, state: context.state, isStale: context.isStale)
                .padding(16)
                .activityBackgroundTint(SurpriseActivityView.background)
                .activitySystemActionForegroundColor(.black)
                .widgetURL(WidgetLink.surprise(context.attributes.promptID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    SurpriseActivityView(attributes: context.attributes, state: context.state, isStale: context.isStale, onDark: true)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                SurpriseMark(size: 23)
            } compactTrailing: {
                if context.isStale {
                    EmptyView()
                } else {
                    SurpriseTimeLeft(context.state, size: 16).frame(maxWidth: 56)
                }
            } minimal: {
                SurpriseMark(size: 22)
            }
            .widgetURL(WidgetLink.surprise(context.attributes.promptID))
            .keylineTint(Color(red: 0.93, green: 0.42, blue: 0.26))
        }
    }
}
