import CoreGraphics
import CoreImage
import DesignSystem
import os
import Persistence
import SwiftUI
import UIKit

/// N20/N26 (§X7): how a piece over the picture looks. The movie's frames and the editor's stage draw it from here, so
/// what is placed on the stage is what the movie shows.
enum OverlayArt {
    /// A word's size and a sticker's side on a 402-point-wide picture, before the person's pinch: as large as TX01 draws them.
    static let textSize: CGFloat = 64
    static let stickerSide: CGFloat = 128

    // MARK: Words and stickers

    /// The piece upright at its size (`unit` is the picture's short side over 402), with room around it for the
    /// outline; nil for confetti and fireworks, which fill the frame.
    static func image(_ piece: MoviePlan.Overlay, unit: CGFloat, typefaces: Typefaces = .current) -> CGImage? {
        let scale = unit * CGFloat(piece.scale)
        switch piece.kind {
        case .text: return word(piece, scale: scale, typefaces: typefaces)
        case .sticker: return piece.sticker.flatMap { sticker($0, side: stickerSide * scale) }
        case .confetti, .fireworks, .sparklers, .snow, .hearts: return nil
        }
    }

    private static func word(_ piece: MoviePlan.Overlay, scale: CGFloat, typefaces: Typefaces) -> CGImage? {
        let text = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let size = textSize * scale
        let colour = color(piece.color)
        let onPlate = piece.backing == .plate
        let ink = onPlate ? (isLight(piece.color) ? color(.plum) : color(.cream)) : colour
        let edge = isLight(piece.color) ? color(.plum) : color(.cream)
        let face = font(piece.font, size: size, typefaces: typefaces, for: text)
        let string = NSAttributedString(string: text, attributes: [.font: face, .foregroundColor: ink])
        // The outline is drawn first and the letters over it, so it rings them without crossing their strokes.
        let outline = NSAttributedString(string: text, attributes: [.font: face, .strokeColor: edge, .strokeWidth: 16])
        let bounds = string.boundingRect(with: CGSize(width: size * 20, height: size * 4), options: [.usesLineFragmentOrigin], context: nil)
        let pad = onPlate ? CGSize(width: size * 0.45, height: size * 0.22) : CGSize(width: size * 0.12, height: size * 0.08)
        let canvas = CGSize(width: ceil(bounds.width + pad.width * 2), height: ceil(bounds.height + pad.height * 2))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            if onPlate {
                colour.setFill()
                handPlate(CGRect(origin: .zero, size: canvas), radius: min(canvas.height / 2, size * 0.5)).fill()
            }
            let rect = CGRect(x: pad.width, y: pad.height, width: bounds.width + 1, height: bounds.height + 1)
            if !onPlate {
                context.cgContext.setLineJoin(.round)
                outline.draw(with: rect, options: [.usesLineFragmentOrigin], context: nil)
            }
            string.draw(with: rect, options: [.usesLineFragmentOrigin], context: nil)
        }.cgImage
    }

    /// TX03's faces: Bold is the heading face, Round the body face at its heaviest, Hand the handwriting face, Type a
    /// typewriter.
    static func font(_ font: OverlayFont, size: CGFloat, typefaces: Typefaces, for text: String = "") -> UIFont {
        let role: Typeface.Role = switch font {
        case .bold: .heading
        case .round: .body
        case .hand: .hand
        case .type: .body
        }
        let typefaces = typefaces.covering(text, role: role)
        return switch font {
        case .bold: TextStyle(.heading, size: size, weight: 700, relativeTo: .largeTitle).ctFont(pointSize: size, typefaces: typefaces) as UIFont
        case .round: TextStyle(.body, size: size, weight: 900, relativeTo: .largeTitle).ctFont(pointSize: size, typefaces: typefaces) as UIFont
        case .hand: TextStyle(.hand, size: size, relativeTo: .largeTitle).ctFont(pointSize: size * 1.15, typefaces: typefaces) as UIFont
        case .type: UIFont.monospacedSystemFont(ofSize: size * 0.9, weight: .bold)
        }
    }

    /// TX03's eight colours.
    static func color(_ color: OverlayColor) -> UIColor {
        switch color {
        case .cream: UIColor(red: 0.984, green: 0.965, blue: 0.937, alpha: 1)
        case .plum: UIColor(red: 0.294, green: 0.161, blue: 0.220, alpha: 1)
        case .coral: UIColor(red: 0.941, green: 0.431, blue: 0.271, alpha: 1)
        case .sun: UIColor(red: 0.957, green: 0.773, blue: 0.259, alpha: 1)
        case .mint: UIColor(red: 0.180, green: 0.769, blue: 0.627, alpha: 1)
        case .sky: UIColor(red: 0.176, green: 0.549, blue: 0.753, alpha: 1)
        case .lilac: UIColor(red: 0.706, green: 0.604, blue: 0.839, alpha: 1)
        case .ink: UIColor(red: 0.118, green: 0.078, blue: 0.094, alpha: 1)
        }
    }

    static func isLight(_ color: OverlayColor) -> Bool {
        [.cream, .sun, .mint, .lilac].contains(color)
    }

    /// A plate with a hand-cut edge, as every card in the app has (never a plain rounded rectangle).
    private static func handPlate(_ rect: CGRect, radius: CGFloat) -> UIBezierPath {
        let r = min(radius, rect.height / 2)
        let wobble = rect.height * 0.035
        let path = UIBezierPath()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY + wobble))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.minY), controlPoint: CGPoint(x: rect.midX, y: rect.minY - wobble))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r * 0.9, y: rect.maxY - wobble), controlPoint: CGPoint(x: rect.maxX + r * 0.25, y: rect.midY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.maxY), controlPoint: CGPoint(x: rect.midX, y: rect.maxY + wobble))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY + wobble), controlPoint: CGPoint(x: rect.minX - r * 0.3, y: rect.midY))
        path.close()
        return path
    }

    /// TX02's stickers, drawn as the design has them: filled, with a plum outline, on a 64-point grid.
    static func sticker(_ sticker: OverlaySticker, side: CGFloat) -> CGImage? {
        guard side >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let cg = context.cgContext
            cg.scaleBy(x: side / 64, y: side / 64)
            let outline = color(.plum)
            outline.setStroke()
            func shape(_ path: UIBezierPath, _ fill: UIColor?) {
                path.lineWidth = 2.5
                path.lineJoinStyle = .round
                path.lineCapStyle = .round
                if let fill { fill.setFill(); path.fill() }
                path.stroke()
            }
            let yellow = color(.sun)
            let coral = color(.coral)
            switch sticker {
            case .heart:
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 32, y: 55))
                p.addCurve(to: CGPoint(x: 8, y: 19), controlPoint1: CGPoint(x: 14, y: 42), controlPoint2: CGPoint(x: 5, y: 31))
                p.addCurve(to: CGPoint(x: 32, y: 18), controlPoint1: CGPoint(x: 11, y: 9), controlPoint2: CGPoint(x: 24, y: 7))
                p.addCurve(to: CGPoint(x: 56, y: 19), controlPoint1: CGPoint(x: 40, y: 7), controlPoint2: CGPoint(x: 53, y: 9))
                p.addCurve(to: CGPoint(x: 32, y: 55), controlPoint1: CGPoint(x: 59, y: 31), controlPoint2: CGPoint(x: 50, y: 42))
                p.close()
                shape(p, coral)
            case .star:
                shape(polygon([(32, 5), (39.5, 23), (58, 24.5), (44, 37), (48.5, 56), (32, 46), (15.5, 56.5), (20, 37), (6, 24), (24.5, 22.5)]), yellow)
            case .sun:
                for (a, b) in [((32, 4), (32, 13)), ((32, 51), (32, 60)), ((4, 32), (13, 32)), ((51, 32), (60, 32)),
                               ((12, 12), (18, 18)), ((46, 46), (52, 52)), ((12, 52), (18, 46)), ((46, 18), (52, 12))] {
                    let ray = UIBezierPath()
                    ray.move(to: CGPoint(x: a.0, y: a.1))
                    ray.addLine(to: CGPoint(x: b.0, y: b.1))
                    shape(ray, nil)
                }
                shape(UIBezierPath(ovalIn: CGRect(x: 19, y: 19, width: 26, height: 26)), yellow)
            case .smile:
                shape(UIBezierPath(ovalIn: CGRect(x: 7, y: 7, width: 50, height: 50)), yellow)
                outline.setFill()
                UIBezierPath(ovalIn: CGRect(x: 21, y: 24, width: 6, height: 6)).fill()
                UIBezierPath(ovalIn: CGRect(x: 37, y: 24, width: 6, height: 6)).fill()
                let mouth = UIBezierPath()
                mouth.move(to: CGPoint(x: 21, y: 37))
                mouth.addCurve(to: CGPoint(x: 43, y: 37), controlPoint1: CGPoint(x: 26, y: 45), controlPoint2: CGPoint(x: 38, y: 45))
                shape(mouth, nil)
            case .flower:
                let pink = UIColor(red: 0.949, green: 0.647, blue: 0.710, alpha: 1)
                for (x, y) in [(32.0, 15.0), (49, 28), (42, 48), (22, 48), (15, 28)] {
                    shape(UIBezierPath(ovalIn: CGRect(x: x - 10, y: y - 10, width: 20, height: 20)), pink)
                }
                shape(UIBezierPath(ovalIn: CGRect(x: 24, y: 24, width: 16, height: 16)), yellow)
            case .partyHat:
                shape(polygon([(32, 6), (52, 56), (12, 56)]), color(.sky))
                coral.setStroke()
                for (a, b) in [((22, 31), (42, 31)), ((17, 44), (47, 44))] {
                    let stripe = UIBezierPath()
                    stripe.move(to: CGPoint(x: a.0, y: a.1))
                    stripe.addLine(to: CGPoint(x: b.0, y: b.1))
                    stripe.lineWidth = 4
                    stripe.lineCapStyle = .round
                    stripe.stroke()
                }
                outline.setStroke()
                shape(UIBezierPath(ovalIn: CGRect(x: 27, y: 1, width: 10, height: 10)), coral)
            case .balloon:
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 32, y: 4))
                p.addCurve(to: CGPoint(x: 50, y: 26), controlPoint1: CGPoint(x: 46, y: 4), controlPoint2: CGPoint(x: 52, y: 16))
                p.addCurve(to: CGPoint(x: 32, y: 45), controlPoint1: CGPoint(x: 48, y: 38), controlPoint2: CGPoint(x: 38, y: 45))
                p.addCurve(to: CGPoint(x: 14, y: 26), controlPoint1: CGPoint(x: 26, y: 45), controlPoint2: CGPoint(x: 16, y: 38))
                p.addCurve(to: CGPoint(x: 32, y: 4), controlPoint1: CGPoint(x: 12, y: 16), controlPoint2: CGPoint(x: 18, y: 4))
                p.close()
                shape(p, coral)
                shape(polygon([(29, 45), (32, 50), (35, 45)]), coral)
                let string = UIBezierPath()
                string.move(to: CGPoint(x: 32, y: 50))
                string.addCurve(to: CGPoint(x: 31, y: 62), controlPoint1: CGPoint(x: 27, y: 54), controlPoint2: CGPoint(x: 37, y: 57))
                shape(string, nil)
            case .sparkle:
                shape(sparkle(center: CGPoint(x: 30, y: 32), radius: 27), yellow)
                shape(sparkle(center: CGPoint(x: 52, y: 13), radius: 7), coral)
            }
        }.cgImage
    }

    private static func polygon(_ points: [(Double, Double)]) -> UIBezierPath {
        let path = UIBezierPath()
        for (index, point) in points.enumerated() {
            let p = CGPoint(x: point.0, y: point.1)
            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.close()
        return path
    }

    private static func sparkle(center c: CGPoint, radius r: CGFloat) -> UIBezierPath {
        let k = r * 0.18
        let path = UIBezierPath()
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), controlPoint: CGPoint(x: c.x + k, y: c.y - k))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), controlPoint: CGPoint(x: c.x + k, y: c.y + k))
        path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), controlPoint: CGPoint(x: c.x - k, y: c.y + k))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), controlPoint: CGPoint(x: c.x - k, y: c.y - k))
        path.close()
        return path
    }

    // MARK: Confetti and fireworks

    /// Seven colours of paper and light.
    private static let festive: [UIColor] = [
        color(.coral), color(.sun), UIColor(red: 0.561, green: 0.722, blue: 0.871, alpha: 1), UIColor(red: 0.612, green: 0.784, blue: 0.643, alpha: 1),
        UIColor(red: 0.949, green: 0.647, blue: 0.710, alpha: 1), color(.cream), color(.lilac),
    ]

    /// A small, fixed random sequence: the same piece looks the same on the stage, in the preview and in the file.
    private struct Seeded {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    /// An effect plays this long, then starts again, for as long as its piece lasts (Andrew, 2026-12-12).
    static let effectRound = 3.0

    /// The frame `seconds` into a confetti or fireworks piece `length` seconds long, `size` in pixels: clear where
    /// nothing flies. Round after round, each fading out over its last half second.
    static func particles(_ kind: OverlayKind, time seconds: Double, length: Double, size: CGSize, seed: UInt64) -> CGImage? {
        guard kind.fillsTheFrame, size.width >= 1, size.height >= 1, seconds >= 0, seconds <= length else { return nil }
        let time = seconds.truncatingRemainder(dividingBy: effectRound)
        let fade = min(max(min(effectRound - time, length - seconds) / 0.5, 0), 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.setAlpha(fade)
            switch kind {
            case .confetti: confetti(cg, time: time, size: size, seed: seed)
            case .fireworks: fireworks(cg, time: time, size: size, seed: seed)
            case .sparklers: sparklers(cg, time: time, size: size, seed: seed)
            case .snow: snow(cg, time: time, size: size, seed: seed)
            case .hearts: hearts(cg, time: time, size: size, seed: seed)
            case .text, .sticker: break
            }
        }.cgImage
    }

    /// Paper falling from above the frame, turning and swaying; it keeps coming for as long as the piece lasts.
    private static func confetti(_ cg: CGContext, time: Double, size: CGSize, seed: UInt64) {
        var random = Seeded(state: seed | 1)
        let unit = min(size.width, size.height) / 402
        for _ in 0..<140 {
            // Most of the paper is in the air within the first second, falling through the frame in two to three.
            let x0 = random.next(), delay = random.next() * 0.9, speed = 0.32 + random.next() * 0.25
            let spin = (random.next() - 0.5) * 9, sway = random.next() * 6.28, colour = festive[Int(random.next() * Double(festive.count)) % festive.count]
            let round = random.next() < 0.3, w = (5 + random.next() * 4) * unit, h = (9 + random.next() * 6) * unit
            // Each piece falls through the frame in a few seconds, then starts again from the top.
            guard time >= delay else { continue }
            let t = (time - delay).truncatingRemainder(dividingBy: 1.25 / speed)
            let y = (-0.08 + speed * t) * size.height
            let x = (x0 + 0.03 * sin(t * 2.2 + sway)) * size.width
            cg.saveGState()
            cg.translateBy(x: x, y: y)
            cg.rotate(by: spin * t)
            // Turning over: the piece narrows and widens.
            cg.scaleBy(x: 1, y: abs(cos(t * 3 + sway)) * 0.8 + 0.2)
            cg.setFillColor(colour.cgColor)
            if round {
                cg.fillEllipse(in: CGRect(x: -w / 2, y: -w / 2, width: w, height: w))
            } else {
                cg.fill(CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
            }
            cg.restoreGState()
        }
    }

    /// Where an effect's tile and tray icon catch it: confetti in full fall, the others mid-way.
    static func previewTime(_ kind: OverlayKind) -> Double {
        switch kind {
        case .confetti: 1.3
        case .snow, .hearts: 1.6
        default: 0.8
        }
    }

    /// Three sparklers lit one after another across the frame: a white-hot core, golden rays flickering every frame,
    /// sparks dropping away.
    private static func sparklers(_ cg: CGContext, time: Double, size: CGSize, seed: UInt64) {
        var random = Seeded(state: seed | 1)
        let unit = min(size.width, size.height) / 402
        let gold = [UIColor(red: 1, green: 0.86, blue: 0.45, alpha: 1), UIColor(red: 1, green: 0.96, blue: 0.78, alpha: 1), UIColor(red: 1, green: 0.68, blue: 0.3, alpha: 1)]
        cg.setLineCap(.round)
        for index in 0..<3 {
            let centre = CGPoint(
                x: (0.2 + 0.3 * Double(index) + (random.next() - 0.5) * 0.12) * size.width, y: (0.2 + random.next() * 0.38) * size.height
            )
            let start = Double(index) * 0.35
            guard time >= start else { continue }
            let age = time - start
            var flicker = Seeded(state: (seed &+ UInt64(index) &* 977 &+ UInt64(age * 24) &* 7919) | 1)
            cg.setFillColor(UIColor(red: 1, green: 0.9, blue: 0.6, alpha: 0.3).cgColor)
            cg.fillEllipse(in: CGRect(x: centre.x - 16 * unit, y: centre.y - 16 * unit, width: 32 * unit, height: 32 * unit))
            for _ in 0..<26 {
                let angle = flicker.next() * 2 * .pi, length = (16 + flicker.next() * 46) * unit
                let colour = gold[Int(flicker.next() * Double(gold.count)) % gold.count]
                let tip = CGPoint(x: centre.x + cos(angle) * length, y: centre.y + sin(angle) * length)
                cg.setStrokeColor(colour.cgColor)
                cg.setLineWidth(1.6 * unit)
                cg.move(to: CGPoint(x: centre.x + cos(angle) * 5 * unit, y: centre.y + sin(angle) * 5 * unit))
                cg.addLine(to: tip)
                cg.strokePath()
                if flicker.next() < 0.3 {
                    cg.setFillColor(colour.cgColor)
                    cg.fillEllipse(in: CGRect(x: tip.x - 2.2 * unit, y: tip.y - 2.2 * unit, width: 4.4 * unit, height: 4.4 * unit))
                }
            }
            cg.setFillColor(UIColor.white.cgColor)
            cg.fillEllipse(in: CGRect(x: centre.x - 4.5 * unit, y: centre.y - 4.5 * unit, width: 9 * unit, height: 9 * unit))
            // Sparks dropping away, each on its own path.
            var drift = Seeded(state: (seed &+ UInt64(index) &* 31) | 1)
            for spark in 0..<12 {
                let dx = (drift.next() - 0.5) * 70 * unit
                let fall = (age + Double(spark) * 0.11).truncatingRemainder(dividingBy: 1.3)
                guard fall < age + 0.001 else { continue }
                let alpha = 1 - fall / 1.3
                cg.setFillColor(gold[spark % gold.count].withAlphaComponent(alpha).cgColor)
                let point = CGPoint(x: centre.x + dx * fall, y: centre.y + 10 * unit + fall * fall * 140 * unit)
                cg.fillEllipse(in: CGRect(x: point.x - 1.8 * unit, y: point.y - 1.8 * unit, width: 3.6 * unit, height: 3.6 * unit))
            }
        }
    }

    /// Flakes of every size drifting down and sideways over the whole frame, coming in softly.
    private static func snow(_ cg: CGContext, time: Double, size: CGSize, seed: UInt64) {
        var random = Seeded(state: seed | 1)
        let unit = min(size.width, size.height) / 402
        let fadeIn = min(time / 0.4, 1)
        for _ in 0..<170 {
            let x0 = random.next(), y0 = random.next(), speed = 0.07 + random.next() * 0.1, phase = random.next() * 6.28
            let radius = (1.4 + random.next() * 3.4) * unit, alpha = (0.55 + random.next() * 0.45) * fadeIn
            let y = ((y0 * 1.1 + speed * time).truncatingRemainder(dividingBy: 1.1) - 0.05) * size.height
            let x = (x0 + 0.025 * sin(time * 1.3 + phase)) * size.width
            cg.setFillColor(UIColor(white: 1, alpha: alpha).cgColor)
            cg.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
    }

    /// Hearts in pinks and coral falling slowly from above, swaying and turning a little.
    private static func hearts(_ cg: CGContext, time: Double, size: CGSize, seed: UInt64) {
        var random = Seeded(state: seed | 1)
        let unit = min(size.width, size.height) / 402
        let pinks = [UIColor(red: 0.93, green: 0.36, blue: 0.47, alpha: 1), UIColor(red: 1, green: 0.6, blue: 0.7, alpha: 1), color(.coral), UIColor(red: 0.98, green: 0.78, blue: 0.83, alpha: 1)]
        // Over the whole frame from the start, coming in softly, as snow does.
        let fadeIn = min(time / 0.4, 1)
        for _ in 0..<34 {
            let x0 = random.next(), y0 = random.next(), speed = 0.12 + random.next() * 0.1, phase = random.next() * 6.28
            let side = (12 + random.next() * 14) * unit, colour = pinks[Int(random.next() * Double(pinks.count)) % pinks.count]
            let t = time
            let y = ((y0 * 1.15 + speed * t).truncatingRemainder(dividingBy: 1.15) - 0.08) * size.height
            let x = (x0 + 0.04 * sin(t * 1.8 + phase)) * size.width
            cg.saveGState()
            cg.translateBy(x: x, y: y)
            cg.rotate(by: 0.35 * sin(t * 1.5 + phase))
            cg.setFillColor(colour.withAlphaComponent(fadeIn).cgColor)
            cg.addPath(heart(side))
            cg.fillPath()
            cg.restoreGState()
        }
    }

    /// A heart `side` wide about the origin, its point down.
    private static func heart(_ side: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: side * 0.38))
        path.addCurve(to: CGPoint(x: -side * 0.5, y: -side * 0.08), control1: CGPoint(x: -side * 0.22, y: side * 0.2), control2: CGPoint(x: -side * 0.5, y: side * 0.08))
        path.addArc(center: CGPoint(x: -side * 0.25, y: -side * 0.08), radius: side * 0.25, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        path.addArc(center: CGPoint(x: side * 0.25, y: -side * 0.08), radius: side * 0.25, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        path.addCurve(to: CGPoint(x: 0, y: side * 0.38), control1: CGPoint(x: side * 0.5, y: side * 0.08), control2: CGPoint(x: side * 0.22, y: side * 0.2))
        path.closeSubpath()
        return path
    }

    /// Bright colours for the sparks: sun, coral, pink, sky, cream, lilac, mint.
    private static let sparks: [UIColor] = [
        UIColor(red: 1, green: 0.82, blue: 0.3, alpha: 1), UIColor(red: 1, green: 0.48, blue: 0.32, alpha: 1), UIColor(red: 1, green: 0.55, blue: 0.7, alpha: 1),
        UIColor(red: 0.45, green: 0.78, blue: 1, alpha: 1), UIColor(red: 1, green: 0.98, blue: 0.92, alpha: 1), UIColor(red: 0.78, green: 0.65, blue: 1, alpha: 1),
        UIColor(red: 0.4, green: 0.92, blue: 0.72, alpha: 1),
    ]

    /// Bursts one after another over the upper part of the frame: a flash, then a ring of sparks in two colours flying
    /// out, dropping a little and fading.
    private static func fireworks(_ cg: CGContext, time: Double, size: CGSize, seed: UInt64) {
        var random = Seeded(state: seed | 1)
        let unit = min(size.width, size.height) / 402
        let every = 0.55, life = 1.5
        cg.setLineCap(.round)
        for index in 0...Int(time / every) {
            let centre = CGPoint(x: (0.18 + random.next() * 0.64) * size.width, y: (0.12 + random.next() * 0.42) * size.height)
            let first = sparks[Int(random.next() * Double(sparks.count)) % sparks.count]
            let second = sparks[Int(random.next() * Double(sparks.count)) % sparks.count]
            let radius = (85 + random.next() * 55) * unit
            let age = time - Double(index) * every
            guard age >= 0, age <= life else { continue }
            let p = age / life
            let reach = radius * (1 - pow(1 - p, 3))
            let alpha = 1 - p * p
            let drop = 34 * unit * p * p
            if p < 0.18 {
                // The flash where it bursts.
                let flash = (1 - p / 0.18) * 26 * unit
                cg.setFillColor(UIColor(white: 1, alpha: 0.9 * (1 - p / 0.18)).cgColor)
                cg.fillEllipse(in: CGRect(x: centre.x - flash, y: centre.y - flash, width: flash * 2, height: flash * 2))
            }
            for spark in 0..<22 {
                let colour = (spark % 2 == 0 ? first : second).withAlphaComponent(alpha)
                let angle = Double(spark) / 22 * 2 * .pi + Double(index)
                let length = spark % 2 == 0 ? 1.0 : 0.82
                let tip = CGPoint(x: centre.x + cos(angle) * reach * length, y: centre.y + sin(angle) * reach * length + drop)
                let tail = CGPoint(x: centre.x + cos(angle) * reach * length * 0.62, y: centre.y + sin(angle) * reach * length * 0.62 + drop * 0.6)
                cg.setStrokeColor(colour.cgColor)
                cg.setLineWidth(3.4 * unit)
                cg.move(to: tail)
                cg.addLine(to: tip)
                cg.strokePath()
                cg.setFillColor(colour.cgColor)
                cg.fillEllipse(in: CGRect(x: tip.x - 3 * unit, y: tip.y - 3 * unit, width: 6 * unit, height: 6 * unit))
            }
        }
    }
}

extension OverlayKind {
    /// N26 (FX03/FX04): the three newer effects' names, in the sheet, the camera's tray and on the lane.
    var effectName: Text {
        switch self {
        case .sparklers: Text("Sparklers", bundle: .module, comment: "Effect (FX03): sparklers lit over the picture")
        case .snow: Text("Snow", bundle: .module, comment: "Effect (FX03): snow falling over the picture")
        case .hearts: Text("Hearts", bundle: .module, comment: "Effect (FX03): hearts falling over the picture")
        case .confetti: Text("Confetti", bundle: .module)
        case .fireworks: Text("Fireworks", bundle: .module)
        case .text, .sticker: Text(verbatim: "")
        }
    }
}

/// Draws words, stickers, confetti and fireworks over frames, the way a movie and a moment's own video show them;
/// each word or sticker is drawn once per size and kept.
final class PieceRenderer: Sendable {
    private struct RasterKey: Hashable {
        let overlay: MoviePlan.Overlay
        let canvas: CGSize
    }
    private let rasters = OSAllocatedUnfairLock<[RasterKey: CIImage]>(initialState: [:])

    /// N20/N26: confetti and fireworks over the whole frame; a word or a sticker turned about its centre where it was
    /// put. Core Image counts from the bottom, and turns the other way.
    func draw(_ overlay: MoviePlan.Overlay, at now: Double, over frame: CIImage, canvas: CGSize, typefaces: Typefaces) -> CIImage {
        if overlay.kind.fillsTheFrame {
            guard let image = OverlayArt.particles(overlay.kind, time: now - overlay.start, length: overlay.duration, size: canvas, seed: overlay.seed) else {
                return frame
            }
            return CIImage(cgImage: image).composited(over: frame)
        }
        let key = RasterKey(overlay: overlay, canvas: canvas)
        let raster = rasters.withLock { $0[key] } ?? {
            let unit = min(canvas.width, canvas.height) / 402
            let made = OverlayArt.image(overlay, unit: unit, typefaces: typefaces).map { CIImage(cgImage: $0) } ?? CIImage.empty()
            rasters.withLock { $0[key] = made }
            return made
        }()
        guard !raster.extent.isEmpty else { return frame }
        let centre = CGPoint(x: overlay.centerX * canvas.width, y: canvas.height - overlay.centerY * canvas.height)
        let placed = CGAffineTransform(translationX: -raster.extent.midX, y: -raster.extent.midY)
            .concatenating(CGAffineTransform(rotationAngle: -overlay.rotation * .pi / 180))
            .concatenating(CGAffineTransform(translationX: centre.x, y: centre.y))
        return raster.transformed(by: placed).composited(over: frame)
    }

}

extension OverlayArt {
    /// The same picture of a word or sticker for screens that draw it often (the stage, the camera, the card); the
    /// last few are kept.
    @MainActor
    static func cachedImage(_ piece: MoviePlan.Overlay, unit: CGFloat) -> CGImage? {
        var look = piece
        // Where and when it is doesn't change how it looks.
        look.start = 0
        look.duration = 0
        look.centerX = 0
        look.centerY = 0
        look.rotation = 0
        // Another language's faces: every word is drawn again.
        if screenFaces != .current {
            screenFaces = .current
            screenImages.removeAll()
        }
        let key = ScreenKey(look: look, unit: unit)
        if let image = screenImages[key] { return image }
        let image = OverlayArt.image(look, unit: unit)
        if screenImages.count > 48 { screenImages.removeAll() }
        screenImages[key] = image
        return image
    }

    private struct ScreenKey: Hashable {
        let look: MoviePlan.Overlay
        let unit: CGFloat
    }

    @MainActor private static var screenImages: [ScreenKey: CGImage?] = [:]
    @MainActor private static var screenFaces: Typefaces?
}

extension [MoviePlan.Overlay] {
    /// A moment's pieces as they lie: the effects under the words and stickers, whichever was added first.
    var layered: [MoviePlan.Overlay] { filter(\.kind.fillsTheFrame) + filter { !$0.kind.fillsTheFrame } }
}

/// TX04: a moment's words, stickers, confetti and fireworks over its card, as its composed video and picture show
/// them: a video's in their seconds as it plays, a photo's all at once. Only drawn; touches go through.
struct MomentPiecesLayer: View {
    let pieces: [MoviePlan.Overlay]
    let isVideo: Bool
    /// A video's player; nil for a photo, and for a video until it has one (its first frame then).
    let playback: ViewerVideoPlayer?
    let size: CGSize
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let unit = min(size.width, size.height) / 402 * displayScale
        let time = playback?.sourceTime ?? (isVideo ? 0 : nil)
        ZStack(alignment: .topLeading) {
            particles
            ForEach(pieces.filter { !$0.kind.fillsTheFrame && (time.map($0.isShown(at:)) ?? true) }) { piece in
                if let image = OverlayArt.cachedImage(piece, unit: unit) {
                    Image(decorative: image, scale: displayScale)
                        .rotationEffect(.degrees(piece.rotation))
                        .position(x: piece.centerX * size.width, y: piece.centerY * size.height)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var particles: some View {
        let effects = pieces.filter(\.kind.fillsTheFrame)
        // The body follows the player's clock, so it starts and stops with each effect.
        let flies = playback.map { player in player.isPlaying && effects.contains { $0.isShown(at: player.sourceTime) } } ?? false
        return TimelineView(.animation(minimumInterval: 1 / 30, paused: !flies)) { timeline in
            // The canvas reads the player's clock, so it must use the tick too: a canvas that doesn't is drawn once
            // and never again (Andrew's device, 2026-12-07: no confetti in Review or a played moment).
            let tick = timeline.date
            Canvas { canvas, area in
                _ = tick
                // Played seconds to the video's own, as the pieces are timed (a trimmed or slow clip).
                let now = playback.map { player in
                    let played = player.main.currentTime().seconds
                    return player.timeline?.source(played) ?? played
                } ?? (isVideo ? 0 : nil)
                let half = CGSize(width: area.width / 2, height: area.height / 2)
                for piece in effects {
                    // A photo's are as its picture has them.
                    let at = now ?? min(piece.start + PhotoComposer.pieceMoment, piece.end - 0.01)
                    guard at.isFinite, piece.isShown(at: at),
                          let image = OverlayArt.particles(piece.kind, time: at - piece.start, length: piece.duration, size: half, seed: piece.seed)
                    else { continue }
                    canvas.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: area))
                }
            }
        }
    }
}
