import Foundation
import Observation
import Persistence

/// N13 (§X8 TR02/TR03): the two handles over a video's seconds. Both cameras share one cut by default; Main or Selfie
/// gives each camera its own ends. At least a second stays.
@MainActor
@Observable
final class TrimModel {
    enum Camera: Hashable, CaseIterable {
        case both, main, selfie
    }

    static let shortest = 1.0

    /// The whole video, in seconds.
    let duration: Double
    let hasSelfie: Bool
    var camera: Camera {
        didSet {
            // Back to one cut: the selfie follows the main camera again.
            if camera == .both { selfie = main }
        }
    }

    private(set) var main: TimeSpan
    private(set) var selfie: TimeSpan
    /// TR02: on, nothing is cut and the ends are only remembered; off, Done cuts the files.
    var keepsWhole = true

    init(duration: Double, hasSelfie: Bool, edits: MomentEdits?) {
        self.duration = max(duration, 0)
        self.hasSelfie = hasSelfie
        let whole = TimeSpan(start: 0, end: max(duration, 0))
        let main = edits?.trim.map { Self.clamped($0, within: whole) } ?? whole
        self.main = main
        let ownSelfie = hasSelfie ? edits?.selfieTrim.map { Self.clamped($0, within: whole) } : nil
        selfie = ownSelfie ?? main
        camera = ownSelfie == nil || ownSelfie == main ? .both : .main
    }

    var whole: TimeSpan { TimeSpan(start: 0, end: duration) }

    /// What the handles show now.
    var span: TimeSpan { camera == .selfie ? selfie : main }

    func setStart(_ seconds: Double) {
        let current = span
        set(TimeSpan(start: min(max(seconds, 0), max(current.end - Self.shortest, 0)), end: current.end))
    }

    func setEnd(_ seconds: Double) {
        let current = span
        set(TimeSpan(start: current.start, end: max(min(seconds, duration), min(current.start + Self.shortest, duration))))
    }

    private func set(_ span: TimeSpan) {
        switch camera {
        case .both:
            main = span
            selfie = span
        case .main: main = span
        case .selfie: selfie = span
        }
    }

    /// Nothing would be cut.
    var isWhole: Bool { main == whole && (!hasSelfie || selfie == whole) }

    /// `base` with these ends: the trim only remembered (Keep the whole video on).
    func edits(_ base: MomentEdits) -> MomentEdits {
        var edits = base
        edits.trim = main == whole ? nil : main
        edits.selfieTrim = hasSelfie && selfie != main ? selfie : nil
        // A slow part outside what's kept goes back to the middle of it.
        if let slow = edits.slowPart, !(slow.start < main.end && slow.end > main.start) { edits.slowPart = nil }
        return edits
    }

    private static func clamped(_ span: TimeSpan, within whole: TimeSpan) -> TimeSpan {
        let start = min(max(span.start, 0), max(whole.end - shortest, 0))
        let end = min(max(span.end, start + shortest), whole.end)
        return TimeSpan(start: start, end: end)
    }

    /// "0:01 – 0:05 · 4 s of 6 s" (TR02), "Selfie 0:02 – 0:05 · 3 s" (TR03).
    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func seconds(_ value: Double) -> Int { max(Int(value.rounded()), 0) }
}
