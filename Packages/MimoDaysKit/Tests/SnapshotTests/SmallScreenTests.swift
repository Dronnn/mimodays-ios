@testable import AppFeature
@testable import Core
import Persistence
import SwiftUI
import Testing
import TestSupport

/// Sheets of a fixed height that no snapshot draws: every control must be on the sheet on the smallest displays.
@MainActor
@Suite(.tags(.snapshot))
struct SmallScreenTests {
    @Test func lookSheet() {
        assertFitsSmallScreens(LookSheet(look: .constant(VideoLook(kind: .warm)), picture: nil), sheetHeight: 340)
    }
}
