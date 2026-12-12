import SwiftUI
import UIKit

/// The picked word or sticker's touch surface over the whole picture: one finger on the piece drags it, two fingers
/// anywhere drag, resize and turn it, all at once, as in Stories. SwiftUI's drag and pinch took turns (Andrew's device,
/// 2026-12-07), so this uses UIKit's recognizers, which run together.
struct PieceGestureSurface: UIViewRepresentable {
    /// Where a one-finger drag or a tap on the piece counts.
    var piece: Piece
    /// The gesture so far: how far it moved, how much it grew, how far it turned.
    let changed: (Change) -> Void
    /// All fingers up: the gesture as it ended.
    let ended: (Change) -> Void
    /// A tap; `onPiece` when it landed on the piece.
    let tapped: (_ onPiece: Bool) -> Void

    /// The piece as drawn, in the surface's points: its middle, size and turn (clockwise).
    struct Piece {
        var center: CGPoint
        var size: CGSize
        var rotation: Angle

        /// On the turned piece, with a little room around it for a finger.
        func contains(_ point: CGPoint) -> Bool {
            let local = unturned(point)
            return abs(local.x) <= size.width / 2 + 12 && abs(local.y) <= size.height / 2 + 12
        }

        /// On one of the frame's corner dots (4 points out from the piece), within a finger's reach.
        func onCorner(_ point: CGPoint) -> Bool {
            let local = unturned(point)
            let corner = CGPoint(x: size.width / 2 + 4, y: size.height / 2 + 4)
            // A small piece keeps its middle for moving it.
            let reach = max(12, min(24, min(size.width, size.height) / 3))
            return hypot(abs(local.x) - corner.x, abs(local.y) - corner.y) <= reach
        }

        /// `point` from the middle, the turn taken off.
        private func unturned(_ point: CGPoint) -> CGPoint {
            let dx = point.x - center.x, dy = point.y - center.y
            let angle = -rotation.radians
            return CGPoint(x: dx * cos(angle) - dy * sin(angle), y: dx * sin(angle) + dy * cos(angle))
        }
    }

    struct Change: Equatable {
        var moved: CGSize = .zero
        var zoom: CGFloat = 1
        var turn: Angle = .zero
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        // VoiceOver reaches the piece itself, with its own actions.
        view.accessibilityElementsHidden = true
        let coordinator = context.coordinator
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch))
        let rotation = UIRotationGestureRecognizer(target: coordinator, action: #selector(Coordinator.rotate))
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap))
        for recognizer in [pan, pinch, rotation, tap] as [UIGestureRecognizer] {
            recognizer.delegate = coordinator
            view.addGestureRecognizer(recognizer)
        }
        return view
    }

    func updateUIView(_: UIView, context: Context) {
        context.coordinator.surface = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: PieceGestureSurface?
        private var change = Change()
        private var active: Set<ObjectIdentifier> = []

        /// Where each part of the gesture starts from: a finger added or lifted, a second pinch or turn, goes on from
        /// where the piece is, no jump.
        private var panBase = CGSize.zero
        private var panTouches = 0
        private var zoomBase: CGFloat = 1
        private var turnBase = Angle.zero
        /// One finger moves the piece only from on it; with two it moves from anywhere.
        private var panHolds = false
        /// A finger on a corner dot resizes around the middle, as the frame's dots promise: how far from the middle it
        /// started (Andrew, 2026-12-07).
        private var cornerReach: CGFloat?

        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            let location = recognizer.location(in: recognizer.view)
            if recognizer.state == .began, let piece = surface?.piece {
                // Where the finger came down: the pan begins only once it has moved a little.
                let step = recognizer.translation(in: recognizer.view)
                let start = CGPoint(x: location.x - step.x, y: location.y - step.y)
                if recognizer.numberOfTouches < 2, piece.onCorner(start) {
                    cornerReach = max(hypot(start.x - piece.center.x, start.y - piece.center.y), 1)
                    zoomBase = change.zoom
                }
                panHolds = cornerReach == nil && piece.contains(start)
            }
            if recognizer.numberOfTouches >= 2 {
                // A second finger: pinch and turn take over the size.
                cornerReach = nil
                panHolds = true
            }
            if let cornerReach, let piece = surface?.piece {
                update(recognizer) {
                    $0.zoom = self.zoomBase * hypot(location.x - piece.center.x, location.y - piece.center.y) / cornerReach
                }
                return
            }
            if recognizer.state == .began || recognizer.numberOfTouches != panTouches {
                panBase = change.moved
                recognizer.setTranslation(.zero, in: recognizer.view)
                panTouches = recognizer.numberOfTouches
            }
            guard panHolds || recognizer.state != .changed else { return }
            let step = recognizer.translation(in: recognizer.view)
            update(recognizer) { $0.moved = CGSize(width: self.panBase.width + step.x, height: self.panBase.height + step.y) }
        }

        @objc func pinch(_ recognizer: UIPinchGestureRecognizer) {
            if recognizer.state == .began { zoomBase = change.zoom }
            update(recognizer) { $0.zoom = self.zoomBase * recognizer.scale }
        }

        @objc func rotate(_ recognizer: UIRotationGestureRecognizer) {
            if recognizer.state == .began { turnBase = change.turn }
            update(recognizer) { $0.turn = self.turnBase + .radians(Double(recognizer.rotation)) }
        }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            guard let surface else { return }
            surface.tapped(surface.piece.contains(recognizer.location(in: recognizer.view)))
        }

        /// Each recognizer keeps its last value until every finger is up; then the whole gesture ends at once.
        private func update(_ recognizer: UIGestureRecognizer, _ apply: (inout Change) -> Void) {
            switch recognizer.state {
            case .began, .changed:
                active.insert(ObjectIdentifier(recognizer))
                apply(&change)
                surface?.changed(change)
            case .ended, .cancelled, .failed:
                guard active.remove(ObjectIdentifier(recognizer)) != nil else { return }
                guard active.isEmpty else { return }
                let done = change
                change = Change()
                panBase = .zero
                panTouches = 0
                zoomBase = 1
                turnBase = .zero
                panHolds = false
                cornerReach = nil
                surface?.ended(done)
            default:
                break
            }
        }

        /// Together with each other only: a tap on the piece isn't a tap on the stage under it too.
        func gestureRecognizer(_ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer) -> Bool {
            first.view === second.view
        }
    }
}
