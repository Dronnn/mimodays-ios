import SwiftUI

/// §W7 MD06: our own five mood faces (Andrew, 2026-12-03), in place of the system emoji. Drawn on a 120×120 grid
/// from the Penpot paths; the lines thicken with the size, so a 22 pt chip face reads like a 150 pt card face.
public struct MoodFace: View {
    public enum Kind: CaseIterable, Sendable {
        case joyful, calm, okay, low, heavy

        /// The face's fill, also a mood-only moment's card and tile colour (lightened there).
        public var color: Color {
            switch self {
            case .joyful: Color(hex: 0xF7BE78)
            case .calm: Color(hex: 0xB2C596)
            case .okay: Color(hex: 0xF8D7C3)
            case .low: Color(hex: 0xD8DBC1)
            case .heavy: Color(hex: 0xCDBDB8)
            }
        }

        /// The paper behind a mood-only moment: the face's colour washed out (MD04 #E4EAD7 for Calm).
        public var paper: Color {
            switch self {
            case .joyful: Color(hex: 0xFBE3C4)
            case .calm: Color(hex: 0xE4EAD7)
            case .okay: Color(hex: 0xFBEADF)
            case .low: Color(hex: 0xECEDE0)
            case .heavy: Color(hex: 0xE8DEDB)
            }
        }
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
            // Strokes are drawn in grid units, so they scale with the face; never thinner than about 0.8 pt.
            func width(_ grid: CGFloat) -> CGFloat { max(grid, 0.8 / k) }
            let line = StrokeStyle(lineWidth: width(6), lineCap: .round, lineJoin: .round)
            let ink = GraphicsContext.Shading.color(Self.plum)

            let blob = Self.blob
            context.fill(blob, with: .color(kind.color))
            context.stroke(blob, with: .color(Self.cream), lineWidth: width(4))

            switch kind {
            case .joyful:
                context.stroke(Self.arc(37, 55, 44, 43, 51, 55), with: ink, style: line)
                context.stroke(Self.arc(69, 55, 76, 43, 83, 55), with: ink, style: line)
                var mouth = Self.arc(38, 67, 60, 98, 82, 67)
                mouth.closeSubpath()
                context.fill(mouth, with: ink)
                context.stroke(mouth, with: ink, style: StrokeStyle(lineWidth: width(5), lineJoin: .round))
                Self.cheeks(in: context, y: 71, opacity: 0.45)
                var ticks = Path()
                ticks.move(to: CGPoint(x: 101, y: 15)); ticks.addLine(to: CGPoint(x: 107, y: 7))
                ticks.move(to: CGPoint(x: 109, y: 23)); ticks.addLine(to: CGPoint(x: 118, y: 20))
                ticks.move(to: CGPoint(x: 95, y: 10)); ticks.addLine(to: CGPoint(x: 95, y: 2))
                context.stroke(ticks, with: .color(Self.coral), style: StrokeStyle(lineWidth: width(4), lineCap: .round))
            case .calm:
                context.stroke(Self.arc(37, 54, 44, 62, 51, 54), with: ink, style: line)
                context.stroke(Self.arc(69, 54, 76, 62, 83, 54), with: ink, style: line)
                context.stroke(Self.arc(48, 76, 60, 85, 72, 76), with: ink, style: line)
                Self.cheeks(in: context, y: 69, opacity: 0.3)
            case .okay:
                Self.eyes(in: context, y: 54)
                context.stroke(Self.arc(47, 77, 60, 80, 73, 77), with: ink, style: line)
            case .low:
                Self.eyes(in: context, y: 58)
                context.stroke(Self.arc(48, 82, 60, 76, 72, 82), with: ink, style: line)
            case .heavy:
                context.stroke(Self.arc(37, 57, 44, 62, 51, 58), with: ink, style: line)
                context.stroke(Self.arc(69, 58, 76, 62, 83, 57), with: ink, style: line)
                var brows = Path()
                brows.move(to: CGPoint(x: 36, y: 48)); brows.addLine(to: CGPoint(x: 50, y: 43))
                brows.move(to: CGPoint(x: 70, y: 43)); brows.addLine(to: CGPoint(x: 84, y: 48))
                context.stroke(brows, with: ink, style: line)
                context.stroke(Self.arc(46, 85, 60, 74, 74, 85), with: ink, style: line)
                var tear = Path()
                tear.move(to: CGPoint(x: 88, y: 63))
                tear.addQuadCurve(to: CGPoint(x: 88, y: 76), control: CGPoint(x: 93, y: 71))
                tear.addQuadCurve(to: CGPoint(x: 88, y: 63), control: CGPoint(x: 83, y: 71))
                context.fill(tear, with: .color(Color(hex: 0x9FB6C9)))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private static let plum = Color(hex: 0x4A2734)
    private static let cream = Color(hex: 0xFBF6EF)
    private static let coral = Color(hex: 0xED7342)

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

    private static func eyes(in context: GraphicsContext, y: CGFloat) {
        for x in [44.0, 76.0] {
            context.fill(Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)), with: .color(plum))
        }
    }

    private static func cheeks(in context: GraphicsContext, y: CGFloat, opacity: Double) {
        for x in [30.0, 90.0] {
            context.fill(Path(ellipseIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12)), with: .color(coral.opacity(opacity)))
        }
    }
}

public extension MoodFace.Kind {
    /// The face as an image to sit inside a line of text ("Mood: (face) Joyful"); VoiceOver skips it.
    @MainActor func inlineImage(size: CGFloat = 18) -> Image {
        let key = "\(self)-\(size)"
        if let cached = MoodFaceImages.cache[key] { return Image(decorative: cached, scale: MoodFaceImages.scale) }
        let renderer = ImageRenderer(content: MoodFace(self).frame(width: size, height: size))
        renderer.scale = MoodFaceImages.scale
        guard let image = renderer.cgImage else { return Image(decorative: CGImage.empty, scale: 1) }
        MoodFaceImages.cache[key] = image
        return Image(decorative: image, scale: MoodFaceImages.scale)
    }
}

@MainActor
private enum MoodFaceImages {
    static let scale: CGFloat = 3
    static var cache: [String: CGImage] = [:]
}

private extension CGImage {
    static let empty: CGImage = {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }()
}

/// MD01's 20 pt outline face: the Log a mood menu item, and a mood chip with no mood yet. Takes the foreground style.
public struct MoodGlyph: View {
    public init() {}

    public var body: some View {
        Canvas { context, size in
            let k = min(size.width, size.height) / 20
            context.scaleBy(x: k, y: k)
            let ink = GraphicsContext.Shading.foreground
            var face = Path()
            face.move(to: CGPoint(x: 10, y: 2.2))
            face.addCurve(to: CGPoint(x: 17.8, y: 10.1), control1: CGPoint(x: 14.6, y: 2), control2: CGPoint(x: 18, y: 5.4))
            face.addCurve(to: CGPoint(x: 9.8, y: 17.8), control1: CGPoint(x: 17.6, y: 14.6), control2: CGPoint(x: 14.4, y: 17.9))
            face.addCurve(to: CGPoint(x: 2.2, y: 9.9), control1: CGPoint(x: 5.3, y: 17.7), control2: CGPoint(x: 2.1, y: 14.4))
            face.addCurve(to: CGPoint(x: 10, y: 2.2), control1: CGPoint(x: 2.3, y: 5.4), control2: CGPoint(x: 5.6, y: 2.3))
            face.closeSubpath()
            context.stroke(face, with: ink, style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
            for x in [7.3, 12.7] {
                context.fill(Path(ellipseIn: CGRect(x: x - 1.1, y: 7.3, width: 2.2, height: 2.2)), with: ink)
            }
            var smile = Path()
            smile.move(to: CGPoint(x: 6.8, y: 12))
            smile.addQuadCurve(to: CGPoint(x: 13.2, y: 12), control: CGPoint(x: 10, y: 14.8))
            context.stroke(smile, with: ink, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

#Preview {
    VStack(spacing: 16) {
        HStack { ForEach(MoodFace.Kind.allCases, id: \.self) { MoodFace($0).frame(width: 62) } }
        HStack { ForEach(MoodFace.Kind.allCases, id: \.self) { MoodFace($0).frame(width: 22) } }
        MoodFace(.calm).frame(width: 150)
        MoodGlyph().frame(width: 20).foregroundStyle(.brown)
    }
    .padding()
    .background(Color(hex: 0xF3E8DE))
}
