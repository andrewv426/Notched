import NotchedCore
import SwiftUI

/// Notched's icon set, drawn on one 16-point grid with one 1.5-point round pen.
enum Glyph {
    case back, forward, onward
    case timer, agents, status
    case reset, previous, next
    case save, check, close, branch
    case key, question, alert
    case speaker, speakerLow, speakerOff
    case chevron

    fileprivate func draw(_ p: inout Path) {
        func line(_ points: (CGFloat, CGFloat)...) {
            p.move(to: CGPoint(x: points[0].0, y: points[0].1))
            for (x, y) in points.dropFirst() { p.addLine(to: CGPoint(x: x, y: y)) }
        }
        func ring(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            p.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        func arc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ from: Double, _ to: Double) {
            let start = Angle(degrees: from).radians
            p.move(to: CGPoint(x: x + r * cos(start), y: y + r * sin(start)))
            p.addArc(center: CGPoint(x: x, y: y), radius: r, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: from > to)
        }
        func dot(_ x: CGFloat, _ y: CGFloat) { line((x, y), (x, y + 0.01)) }
        func speakerBody() {
            line((2.5, 6.4), (4.4, 6.4), (7.6, 3.8), (7.6, 12.2), (4.4, 9.6), (2.5, 9.6), (2.5, 6.4))
        }

        switch self {
        case .back: line((10.5, 3), (5, 8), (10.5, 13))
        case .forward: line((5.5, 3), (11, 8), (5.5, 13))
        case .onward:
            line((2.75, 8), (13.25, 8))
            line((8.8, 3.5), (13.25, 8), (8.8, 12.5))
        case .timer:
            ring(8, 9, 5.25)
            line((6.6, 1.75), (9.4, 1.75))
            line((8, 9), (8, 6))
        case .agents:
            line((2.75, 4), (6.75, 8), (2.75, 12))
            line((8.75, 12), (13.25, 12))
        case .status: line((1.75, 8.5), (4.5, 8.5), (6.5, 3.25), (9.5, 13), (11.5, 8.5), (14.25, 8.5))
        case .reset:
            arc(8, 8.5, 5.25, -135, 170)
            line((3.9, 1.9), (4.1, 5), (7.2, 4.8))
        case .previous:
            line((12.5, 4), (6, 8), (12.5, 12), (12.5, 4))
            line((3.25, 4), (3.25, 12))
        case .next:
            line((3.5, 4), (10, 8), (3.5, 12), (3.5, 4))
            line((12.75, 4), (12.75, 12))
        case .save:
            line((2.5, 4), (11, 4))
            line((2.5, 8), (8, 8))
            line((2.5, 12), (6.5, 12))
            line((11.5, 8.5), (11.5, 13.5))
            line((9, 11), (14, 11))
        case .check: line((3, 8.5), (6.5, 12), (13, 4.5))
        case .chevron: line((3.5, 6), (8, 10.5), (12.5, 6))
        case .close:
            line((4.5, 4.5), (11.5, 11.5))
            line((11.5, 4.5), (4.5, 11.5))
        case .branch:
            ring(4.5, 3.5, 1.5)
            ring(4.5, 12.5, 1.5)
            ring(11.5, 5, 1.5)
            line((4.5, 5), (4.5, 11))
            p.move(to: CGPoint(x: 11.5, y: 6.5))
            p.addQuadCurve(to: CGPoint(x: 4.5, y: 10.5), control: CGPoint(x: 11.5, y: 10))
        case .key:
            ring(4.75, 8, 2.75)
            line((7.5, 8), (14, 8), (14, 11))
            line((11, 8), (11, 10.25))
        case .question:
            p.move(to: CGPoint(x: 5, y: 5.6))
            p.addCurve(to: CGPoint(x: 11, y: 5.6), control1: CGPoint(x: 5, y: 1.8), control2: CGPoint(x: 11, y: 1.8))
            p.addCurve(to: CGPoint(x: 8, y: 9.6), control1: CGPoint(x: 11, y: 7.8), control2: CGPoint(x: 8, y: 7.4))
            dot(8, 13)
        case .alert:
            line((8, 2.75), (8, 9))
            dot(8, 12.75)
        case .speaker:
            speakerBody()
            arc(7.6, 8, 2.9, -42, 42)
            arc(7.6, 8, 5.7, -42, 42)
        case .speakerLow:
            speakerBody()
            arc(7.6, 8, 2.9, -42, 42)
        case .speakerOff:
            speakerBody()
            line((10.5, 6.25), (14, 9.75))
            line((14, 6.25), (10.5, 9.75))
        }
    }

    fileprivate var isSolid: Bool { self == .previous || self == .next }
}

struct GlyphShape: Shape {
    let glyph: Glyph

    func path(in rect: CGRect) -> Path {
        var p = Path()
        glyph.draw(&p)
        return p.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 16, y: rect.height / 16))
    }
}

struct GlyphIcon: View {
    let glyph: Glyph
    var size: CGFloat = 14
    /// The pen on the 16-point grid.
    var pen: CGFloat = 1.5

    init(_ glyph: Glyph, size: CGFloat = 14, pen: CGFloat = 1.5) {
        self.glyph = glyph
        self.size = size
        self.pen = pen
    }

    var body: some View {
        let style = StrokeStyle(lineWidth: pen * size / 16, lineCap: .round, lineJoin: .round)
        ZStack {
            if glyph.isSolid { GlyphShape(glyph: glyph).fill() }
            GlyphShape(glyph: glyph).stroke(style: style)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A glyph that writes itself when it appears.
struct DrawnGlyph: View {
    let glyph: Glyph
    let size: CGFloat
    let pen: CGFloat
    @State private var isDrawn = false

    var body: some View {
        GlyphShape(glyph: glyph)
            .trim(to: isDrawn ? 1 : 0)
            .stroke(style: StrokeStyle(lineWidth: pen * size / 16, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .onAppear { withAnimation(Motion.draw.delay(0.12)) { isDrawn = true } }
    }
}

/// Each agent's own logo, in one colour.
struct AgentMark: View {
    let tool: AgentTool
    var size: CGFloat = 16

    var body: some View {
        Image(tool.rawValue).resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel(tool.name)
    }
}

/// Play and pause as one shape: the triangle splits down the middle and squares off into two bars.
struct PlayPause: View {
    let isPlaying: Bool
    var size: CGFloat = 15

    var body: some View {
        Halves(bars: isPlaying ? 1 : 0)
            .fill()
            .overlay(Halves(bars: isPlaying ? 1 : 0).stroke(style: StrokeStyle(lineWidth: size * 0.1, lineJoin: .round)))
            .frame(width: size, height: size)
            .animation(Motion.swap, value: isPlaying)
            .accessibilityHidden(true)
    }

    private struct Halves: Shape {
        /// 0 is the triangle, 1 the two bars.
        var bars: CGFloat

        var animatableData: CGFloat {
            get { bars }
            set { bars = newValue }
        }

        func path(in rect: CGRect) -> Path {
            func quad(_ play: [(CGFloat, CGFloat)], _ pause: [(CGFloat, CGFloat)]) -> Path {
                var p = Path()
                p.addLines(zip(play, pause).map { a, b in
                    CGPoint(x: rect.minX + rect.width * (a.0 + (b.0 - a.0) * bars),
                            y: rect.minY + rect.height * (a.1 + (b.1 - a.1) * bars))
                })
                p.closeSubpath()
                return p
            }
            var p = quad([(0.2, 0.1), (0.56, 0.3), (0.56, 0.7), (0.2, 0.9)], [(0.18, 0.1), (0.36, 0.1), (0.36, 0.9), (0.18, 0.9)])
            p.addPath(quad([(0.54, 0.29), (0.92, 0.5), (0.92, 0.5), (0.54, 0.71)], [(0.64, 0.1), (0.82, 0.1), (0.82, 0.9), (0.64, 0.9)]))
            return p
        }
    }
}
