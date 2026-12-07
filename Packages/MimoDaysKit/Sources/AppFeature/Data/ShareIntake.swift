import Core
import Foundation
import os
import ShareFeature

/// P3d: what "Add to MimoDays" saved from another app comes in when MimoDays opens: photos, Live Photos and videos
/// through Import's own reading (their date and place, files already here skipped), a text as a written moment at
/// the time it was shared. Each Save leaves the inbox once it came in; one that didn't (MimoDays ended, no space)
/// comes in next time, its files already here skipped and its texts not twice.
@MainActor
enum ShareIntake {
    private static var isRunning = false
    private static let logger = Logger(subsystem: "MimoDays", category: "Share")

    /// Brings in every waiting Save; true when something came in.
    @discardableResult
    static func bringIn(_ inbox: ShareInbox?, library: MediaLibrary, saver: MomentSaver, lookup: any PlaceLookup) async -> Bool {
        guard let inbox, !isRunning else { return false }
        isRunning = true
        defer { isRunning = false }
        inbox.removeUnfinished()
        var cameIn = false
        for delivery in inbox.deliveries() {
            let taken = inbox.take(delivery)
            var textsIn = true
            for text in taken.texts {
                do {
                    _ = try saver.saveText(TextMomentDraft(capturedAt: CaptureTime(instant: delivery.sharedAt, timeZone: delivery.timeZone), body: text))
                    cameIn = true
                } catch {
                    textsIn = false
                    logger.error("A shared text couldn't be saved: \(String(describing: error), privacy: .public)")
                }
            }
            if textsIn { inbox.removeTexts(delivery) }
            var filesIn = taken.isWhole
            if !taken.files.isEmpty {
                let model = PhotoImportModel(library: library, saver: saver, lookup: lookup)
                model.keepsPlace = delivery.keepsPlace
                await model.load(taken.files)
                // Nobody to ask here: a Live Photo whose motion won't play comes in as its still, and a motion whose
                // still is already here joins that moment.
                for id in model.motionFailed { model.importAsStill(id) }
                if !model.motionToAttach.isEmpty {
                    if !(await model.attachAllMotion()) { filesIn = false }
                    cameIn = true
                }
                if !model.new.isEmpty {
                    if !(await model.importAll()) {
                        filesIn = false
                        logger.error("Some shared files couldn't be brought in; they wait in the inbox for next time")
                    }
                    cameIn = true
                }
                model.discard()
            }
            // Only what came in whole leaves: the rest waits for the next opening (what's here by then is skipped).
            if textsIn, filesIn { inbox.remove(delivery) }
        }
        return cameIn
    }
}
