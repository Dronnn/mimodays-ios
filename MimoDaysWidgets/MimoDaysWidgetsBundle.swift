import SwiftUI
import WidgetKit

/// P8.2: On this day and Random memory on the Home Screen, and the MimoDays Camera control (P8.1); N14.4: Catch,
/// This month and the line over the clock on the Lock Screen; N14.5: an open surprise as a Live Activity.
@main
struct MimoDaysWidgetsBundle: WidgetBundle {
    var body: some Widget {
        OnThisDayWidget()
        RandomMemoryWidget()
        CatchWidget()
        ThisMonthWidget()
        CameraControl()
        SurpriseLiveActivity()
    }
}
