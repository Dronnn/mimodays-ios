import SwiftUI

public extension EnvironmentValues {
    /// Whether the status bar sits above the app's content. iPhone Duo's outer display puts it on the side, with the
    /// tab bar (HIG, Designing for iPhone Duo), so nothing is above the content there.
    @Entry var statusBarOnTop = true
}
