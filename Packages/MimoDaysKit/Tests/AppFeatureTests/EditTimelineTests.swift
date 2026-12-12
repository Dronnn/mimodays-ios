@preconcurrency import AVFoundation
@testable import AppFeature
@testable import Core
import CoreImage
import Foundation
import Persistence
import Testing

/// N13/N23/N25: a moment's video as it plays - kept seconds, a slow part, a look.
struct EditTimelineTests {
    @Test func aTrimKeepsItsSecondsAndMapsBothWays() {
        let timeline = EditTimeline(edits: MomentEdits(trim: TimeSpan(start: 1, end: 5)), duration: 6)
        #expect(timeline.kept == TimeSpan(start: 1, end: 5) && timeline.duration == 4)
        #expect(timeline.source(0) == 1 && timeline.source(2) == 3 && timeline.source(9) == 5)
        #expect(timeline.played(3) == 2 && timeline.played(0) == 0)
    }

    @Test func aTrimTooShortOrOutsideTheVideoKeepsItWhole() {
        #expect(EditTimeline(edits: MomentEdits(trim: TimeSpan(start: 2, end: 2.05)), duration: 6).kept == TimeSpan(start: 0, end: 6))
        #expect(EditTimeline(edits: MomentEdits(trim: TimeSpan(start: 4, end: 20)), duration: 6).kept == TimeSpan(start: 4, end: 6))
        #expect(EditTimeline(edits: nil, duration: 6).duration == 6)
    }

    @Test func theSlowPartPlaysLongerInsideTheKeptSeconds() {
        // 240 fps: 8 times slower; the middle half of 8 s is 2...6, kept 1...7.
        let timeline = EditTimeline(edits: MomentEdits(trim: TimeSpan(start: 1, end: 7), frameRate: 240), duration: 8)
        #expect(timeline.slow == TimeSpan(start: 2, end: 6) && timeline.factor == 8)
        #expect(timeline.duration == 1 + 32 + 1)
        #expect(timeline.source(1) == 2 && timeline.source(17) == 4 && timeline.source(33.5) == 6.5)
        #expect(timeline.played(4) == 17 && timeline.played(6.5) == 33.5)
        // Normal video: nothing slowed whatever the part says.
        #expect(EditTimeline(edits: MomentEdits(slowPart: TimeSpan(start: 1, end: 2)), duration: 4).slow == nil)
    }

    /// P15.2: 2, 4 or 8 times, never fewer than 30 new pictures a second.
    @Test func theSlowdownIsChosenAfterFilming() {
        func factor(_ rate: Double, _ times: Int?) -> Double { EditTimeline(edits: MomentEdits(frameRate: rate, slowTimes: times), duration: 8).factor }
        #expect(MomentEdits(frameRate: 240).slowChoices == [2, 4, 8] && MomentEdits(frameRate: 120).slowChoices == [2, 4])
        #expect(MomentEdits(frameRate: 60).slowChoices.isEmpty)
        #expect(factor(240, nil) == 8 && factor(240, 4) == 4 && factor(240, 2) == 2)
        #expect(factor(120, nil) == 4 && factor(120, 2) == 2 && factor(120, 8) == 4)
        #expect(EditTimeline(edits: MomentEdits(frameRate: 240, slowTimes: 2), duration: 8).duration == 12)
    }

    @Test func compositionsAreCutAndStretched() async throws {
        let url = try await SimulatedMedia.writeClip(.back, seconds: 4, sideways: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let trimmed = MomentEdits(trim: TimeSpan(start: 1, end: 3))
        let main = try await VideoComposer.mainStream(url, edits: trimmed)
        #expect(abs(try await main.load(.duration).seconds - 2) < 0.1)
        let untouched = try await VideoComposer.mainStream(url, edits: MomentEdits(look: VideoLook(kind: .warm)))
        #expect(untouched is AVURLAsset)

        let slow = MomentEdits(frameRate: 120, slowPart: TimeSpan(start: 1, end: 2))
        let composed = try await VideoComposer.compose(
            mainURL: url, selfieURL: nil,
            timing: VideoTiming(duration: 4, selfieOffset: 0, hasAudio: false, mainPosition: .back, edits: slow)
        )
        // 1 s slowed 4 times: 3 + 4 seconds.
        #expect(abs(try await composed.asset.load(.duration).seconds - 7) < 0.1)

        let selfie = try await VideoComposer.selfieStream(url, offset: 0, mainDuration: CMTime(seconds: 4, preferredTimescale: 600), edits: trimmed)
        #expect(abs(try await selfie.load(.duration).seconds - 2) < 0.1)
    }

    @Test func everyLookDrawsAndNoneLeavesThePicture() {
        let image = CIImage(color: CIColor(red: 0.6, green: 0.4, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let context = CIContext()
        func pixel(_ image: CIImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 4, y: 4, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let plain = pixel(image)
        #expect(pixel(LookFilter.apply(VideoLook(kind: VideoLookKind.none), to: image)) == plain)
        for kind in VideoLookKind.allCases where kind != .none {
            let looked = LookFilter.apply(VideoLook(kind: kind), to: image, at: 1)
            #expect(looked.extent == image.extent, "\(kind)")
            #expect(pixel(looked) != plain, "\(kind)")
        }
        let gray = pixel(LookFilter.apply(VideoLook(kind: .blackAndWhite, strength: 1), to: image))
        #expect(abs(Int(gray[0]) - Int(gray[2])) <= 2)
    }
}
