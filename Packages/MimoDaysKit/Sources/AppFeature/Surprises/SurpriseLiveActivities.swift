import ActivityKit
import Foundation
import os
import WidgetFeature

/// N14.5 (§X9): the surprise to show as a Live Activity, open now or coming next; nil shows none.
struct SurpriseActivityPlan: Equatable, Sendable {
    var promptID: UUID
    var start: Date
    var end: Date
}

/// Keeps at most one surprise Live Activity, the one planned.
@MainActor
protocol SurpriseActivityBooking: AnyObject {
    func book(_ plan: SurpriseActivityPlan?, language: String) async
}

/// ActivityKit: a surprise still to come is booked for its time (iOS 26 scheduled Live Activities), so nothing has to
/// run then; one already open starts at once. Anything else ends at once.
@MainActor
final class LiveSurpriseActivities: SurpriseActivityBooking {
    private let logger = Logger(subsystem: "MimoDays", category: "Surprises")
    /// Ended here: gone for a reason of ours, not swiped away.
    private var endedHere: Set<String> = []
    /// The surprise and time whose activity was swiped away: not booked again while they're the ones to show; Remind
    /// me later's new time is.
    private var swipedAway: (promptID: UUID, start: Date)?

    /// Booked or showing; not ended or gone.
    private static func isLive(_ state: ActivityState) -> Bool {
        if state == .active { return true }
        if #available(iOS 26, *) { return state == .pending }
        return false
    }

    func book(_ plan: SurpriseActivityPlan?, language: String) async {
        let now = Date()
        if let swiped = swipedAway, swiped.promptID != plan?.promptID || swiped.start != plan?.start { swipedAway = nil }
        var kept = false
        for activity in Activity<SurpriseActivityAttributes>.activities {
            let isThis = plan?.promptID == activity.attributes.promptID
            // Swiped off the Lock Screen: that surprise doesn't come back there; its notification still does.
            if isThis, let plan, activity.content.state.start == plan.start, activity.activityState == .dismissed, !endedHere.contains(activity.id) {
                swipedAway = (plan.promptID, plan.start)
            }
            let state = SurpriseActivityAttributes.ContentState(start: plan?.start ?? now, end: plan?.end ?? now)
            let same = isThis && activity.attributes.language == language && activity.content.state == state && Self.isLive(activity.activityState)
            if same, !kept {
                kept = true
                continue
            }
            endedHere.insert(activity.id)
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        guard !kept, swipedAway == nil, let plan, plan.end > now, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = SurpriseActivityAttributes(promptID: plan.promptID, language: language)
        let content = ActivityContent(state: SurpriseActivityAttributes.ContentState(start: plan.start, end: plan.end), staleDate: plan.end)
        do {
            if plan.start > now {
                guard #available(iOS 26, *) else { return }
                let alert = AlertConfiguration(title: WidgetText.surprise, body: WidgetText.surpriseInvitation, sound: .default)
                _ = try Activity.request(attributes: attributes, content: content, pushType: nil, style: .standard, alertConfiguration: alert, start: plan.start)
            } else {
                _ = try Activity.request(attributes: attributes, content: content, pushType: nil)
            }
        } catch {
            // In the background, or Live Activities are off: the notification still comes.
            logger.info("No surprise Live Activity: \(error.localizedDescription, privacy: .public)")
        }
    }
}
