import SwiftUI
import UIKit

/// §W7 MD06: our own five mood faces (Andrew, 2026-12-03), in place of the system emoji. Drawn on a 120×120 grid
/// from the Penpot paths; the lines thicken with the size, so a 22 pt chip face reads like a 150 pt card face. The same
/// marks draw the SwiftUI face and a movie's mood card (`draw(_:in:rect:)`).
public struct MoodFace: View {
    public enum Kind: CaseIterable, Sendable {
        case joyful, calm, okay, low, heavy

        /// The face's fill.
        var fillHex: UInt32 {
            switch self {
            case .joyful: 0xF7BE78
            case .calm: 0xB2C596
            case .okay: 0xF8D7C3
            case .low: 0xD8DBC1
            case .heavy: 0xCDBDB8
            }
        }

        /// The paper behind a mood alone: the face's colour washed out (MD04 #E4EAD7 for Calm).
        var paperHex: UInt32 {
            switch self {
            case .joyful: 0xFBE3C4
            case .calm: 0xE4EAD7
            case .okay: 0xFBEADF
            case .low: 0xECEDE0
            case .heavy: 0xE8DEDB
            }
        }

        public var color: Color { Color(hex: fillHex) }
        public var paper: Color { Color(hex: paperHex) }
        public var paperUIColor: UIColor { MoodFace.uiColor(paperHex) }
    }

    let kind: Kind

    public init(_ kind: Kind) {
        self.kind = kind
    }

    public var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let k = side / 120
            context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            context.scaleBy(x: k, y: k)
            for mark in Self.marks(kind) {
                let color = Color(hex: mark.hex).opacity(mark.opacity)
                if mark.fillsPath { context.fill(mark.path, with: .color(color)) }
                if let width = mark.lineWidth {
                    // Grid units, so they scale with the face; never thinner than about 0.8 pt.
                    context.stroke(mark.path, with: .color(color), style: StrokeStyle(lineWidth: max(width, 0.8 / k), lineCap: mark.cap, lineJoin: .round))
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    /// The face in a Core Graphics context, for pictures drawn without SwiftUI (a movie's mood card).
    public static func draw(_ kind: Kind, in context: CGContext, rect: CGRect) {
        let side = min(rect.width, rect.height)
        let k = side / 120
        context.saveGState()
        context.translateBy(x: rect.minX + (rect.width - side) / 2, y: rect.minY + (rect.height - side) / 2)
        context.scaleBy(x: k, y: k)
        for mark in marks(kind) {
            let color = uiColor(mark.hex).withAlphaComponent(mark.opacity).cgColor
            if mark.fillsPath {
                context.addPath(mark.path.cgPath)
                context.setFillColor(color)
                context.fillPath()
            }
            if let width = mark.lineWidth {
                context.addPath(mark.path.cgPath)
                context.setStrokeColor(color)
                context.setLineWidth(max(width, 0.8 / k))
                context.setLineCap(mark.cap)
                context.setLineJoin(.round)
                context.strokePath()
            }
        }
        context.restoreGState()
    }

    /// The words on a mood's paper, plum in both appearances.
    public static let ink = Color(hex: 0x2A1B21)
    public static let inkUIColor = uiColor(0x2A1B21)

    private static let plum: UInt32 = 0x4A2734
    private static let cream: UInt32 = 0xFBF6EF
    private static let coral: UInt32 = 0xED7342

    /// One shape of a face: filled, stroked (in grid units), or both.
    private struct Mark {
        let path: Path
        var hex: UInt32
        var opacity: Double = 1
        var fillsPath = false
        var lineWidth: CGFloat?
        var cap: CGLineCap = .round
    }

    private static func marks(_ kind: Kind) -> [Mark] {
        var marks = [
            Mark(path: blob, hex: kind.fillHex, fillsPath: true),
            Mark(path: blob, hex: cream, lineWidth: 4),
        ]
        func line(_ path: Path) -> Mark { Mark(path: path, hex: plum, lineWidth: 6) }
        switch kind {
        case .joyful:
            marks += [line(arc(37, 55, 44, 43, 51, 55)), line(arc(69, 55, 76, 43, 83, 55))]
            var mouth = arc(38, 67, 60, 98, 82, 67)
            mouth.closeSubpath()
            marks.append(Mark(path: mouth, hex: plum, fillsPath: true, lineWidth: 5))
            marks += cheeks(y: 71, opacity: 0.45)
            var ticks = Path()
            ticks.move(to: CGPoint(x: 101, y: 15)); ticks.addLine(to: CGPoint(x: 107, y: 7))
            ticks.move(to: CGPoint(x: 109, y: 23)); ticks.addLine(to: CGPoint(x: 118, y: 20))
            ticks.move(to: CGPoint(x: 95, y: 10)); ticks.addLine(to: CGPoint(x: 95, y: 2))
            marks.append(Mark(path: ticks, hex: coral, lineWidth: 4))
        case .calm:
            marks += [line(arc(37, 54, 44, 62, 51, 54)), line(arc(69, 54, 76, 62, 83, 54)), line(arc(48, 76, 60, 85, 72, 76))]
            marks += cheeks(y: 69, opacity: 0.3)
        case .okay:
            marks += eyes(y: 54) + [line(arc(47, 77, 60, 80, 73, 77))]
        case .low:
            marks += eyes(y: 58) + [line(arc(48, 82, 60, 76, 72, 82))]
        case .heavy:
            marks += [line(arc(37, 57, 44, 62, 51, 58)), line(arc(69, 58, 76, 62, 83, 57))]
            var brows = Path()
            brows.move(to: CGPoint(x: 36, y: 48)); brows.addLine(to: CGPoint(x: 50, y: 43))
            brows.move(to: CGPoint(x: 70, y: 43)); brows.addLine(to: CGPoint(x: 84, y: 48))
            marks += [line(brows), line(arc(46, 85, 60, 74, 74, 85))]
            var tear = Path()
            tear.move(to: CGPoint(x: 88, y: 63))
            tear.addQuadCurve(to: CGPoint(x: 88, y: 76), control: CGPoint(x: 93, y: 71))
            tear.addQuadCurve(to: CGPoint(x: 88, y: 63), control: CGPoint(x: 83, y: 71))
            marks.append(Mark(path: tear, hex: 0x9FB6C9, fillsPath: true))
        }
        return marks
    }

    /// The uneven outline every face shares.
    private static let blob: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 58, y: 8))
        path.addCurve(to: CGPoint(x: 103, y: 23), control1: CGPoint(x: 74, y: 5), control2: CGPoint(x: 92, y: 10))
        path.addCurve(to: CGPoint(x: 112, y: 66), control1: CGPoint(x: 113, y: 35), control2: CGPoint(x: 115, y: 50))
        path.addCurve(to: CGPoint(x: 80, y: 109), control1: CGPoint(x: 109, y: 84), control2: CGPoint(x: 98, y: 101))
        path.addCurve(to: CGPoint(x: 30, y: 105), control1: CGPoint(x: 64, y: 116), control2: CGPoint(x: 44, y: 114))
        path.addCurve(to: CGPoint(x: 8, y: 61), control1: CGPoint(x: 15, y: 95), control2: CGPoint(x: 7, y: 79))
        path.addCurve(to: CGPoint(x: 29, y: 18), control1: CGPoint(x: 9, y: 44), control2: CGPoint(x: 15, y: 28))
        path.addCurve(to: CGPoint(x: 58, y: 8), control1: CGPoint(x: 37, y: 12), control2: CGPoint(x: 47, y: 9))
        path.closeSubpath()
        return path
    }()

    /// A quadratic stroke from (x0, y0) through the control (cx, cy) to (x1, y1).
    private static func arc(_ x0: CGFloat, _ y0: CGFloat, _ cx: CGFloat, _ cy: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: x0, y: y0))
        path.addQuadCurve(to: CGPoint(x: x1, y: y1), control: CGPoint(x: cx, y: cy))
        return path
    }

    private static func eyes(y: CGFloat) -> [Mark] {
        [44.0, 76.0].map { Mark(path: Path(ellipseIn: CGRect(x: $0 - 5, y: y - 5, width: 10, height: 10)), hex: plum, fillsPath: true) }
    }

    private static func cheeks(y: CGFloat, opacity: Double) -> [Mark] {
        [30.0, 90.0].map { Mark(path: Path(ellipseIn: CGRect(x: $0 - 6, y: y - 6, width: 12, height: 12)), hex: coral, opacity: opacity, fillsPath: true) }
    }

    static func uiColor(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

public extension MoodFace.Kind {
    /// The face as an image to sit inside a line of text ("Mood: (face) Joyful"); VoiceOver skips it.
    @MainActor func inlineImage(size: CGFloat = 18) -> Image {
        let key = "\(self)-\(size)"
        if let cached = MoodFaceImages.cache[key] { return Image(decorative: cached, scale: MoodFaceImages.scale) }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: MoodFaceImages.format)
        let image = renderer.image { MoodFace.draw(self, in: $0.cgContext, rect: CGRect(x: 0, y: 0, width: size, height: size)) }
        guard let cgImage = image.cgImage else { return Image(uiImage: image) }
        MoodFaceImages.cache[key] = cgImage
        return Image(decorative: cgImage, scale: MoodFaceImages.scale)
    }
}

@MainActor
private enum MoodFaceImages {
    static let scale: CGFloat = 3
    static var cache: [String: CGImage] = [:]
    static let format: UIGraphicsImageRendererFormat = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return format
    }()
}

#Preview {
    VStack(spacing: 16) {
        HStack { ForEach(MoodFace.Kind.allCases, id: \.self) { MoodFace($0).frame(width: 62) } }
        HStack { ForEach(MoodFace.Kind.allCases, id: \.self) { MoodFace($0).frame(width: 22) } }
        MoodFace(.calm).frame(width: 150)
    }
    .padding()
    .background(Color(hex: 0xF3E8DE))
}
