@testable import AppFeature
import Foundation
import Persistence
import Testing

/// N13 (§X8 TR02/TR03): the handles.
@MainActor
struct TrimModelTests {
    @Test func bothCamerasShareOneCutAndASecondAlwaysStays() {
        let model = TrimModel(duration: 6, hasSelfie: true, edits: nil)
        #expect(model.camera == .both && model.isWhole)
        model.setStart(1)
        model.setEnd(5)
        #expect(model.main == TimeSpan(start: 1, end: 5) && model.selfie == model.main)
        model.setStart(4.8)
        #expect(model.main == TimeSpan(start: 4, end: 5), "never shorter than a second")
        model.setEnd(-3)
        #expect(model.main == TimeSpan(start: 4, end: 5))
        let edits = model.edits(MomentEdits(look: VideoLook(kind: .warm)))
        #expect(edits.trim == TimeSpan(start: 4, end: 5) && edits.selfieTrim == nil && edits.look == VideoLook(kind: .warm))
    }

    @Test func eachCameraGetsItsOwnEnds() {
        let model = TrimModel(duration: 6, hasSelfie: true, edits: nil)
        model.camera = .main
        model.setStart(1)
        model.camera = .selfie
        model.setStart(2)
        model.setEnd(5)
        #expect(model.span == TimeSpan(start: 2, end: 5) && model.main == TimeSpan(start: 1, end: 6))
        let edits = model.edits(MomentEdits())
        #expect(edits.trim == TimeSpan(start: 1, end: 6) && edits.selfieTrim == TimeSpan(start: 2, end: 5))
        // Opened again, it starts on its own ends; back to Both, the selfie follows the main camera.
        let again = TrimModel(duration: 6, hasSelfie: true, edits: edits)
        #expect(again.camera == .main && again.selfie == TimeSpan(start: 2, end: 5))
        again.camera = .both
        #expect(again.edits(MomentEdits()).selfieTrim == nil)
    }

    @Test func theWholeVideoLeavesNoTrim() {
        let model = TrimModel(duration: 4, hasSelfie: false, edits: MomentEdits(trim: TimeSpan(start: 1, end: 3), slowPart: TimeSpan(start: 3.2, end: 3.8)))
        #expect(!model.isWhole)
        let edits = model.edits(MomentEdits(slowPart: TimeSpan(start: 3.2, end: 3.8)))
        #expect(edits.slowPart == nil, "a slow part outside the kept seconds goes back to the middle")
        model.setStart(0)
        model.setEnd(4)
        #expect(model.isWhole && model.edits(MomentEdits()).isEmpty)
    }
}
