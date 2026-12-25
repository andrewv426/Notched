import AppKit
import NotchedCore
import SwiftUI

/// The app's one meter: a row of notches hanging from a line, like a ruler's. Progress, position and
/// volume are all drawn with it. The notches drop in one after another when it appears, and a
/// change runs along the row.
struct Notches: View {
    let count: Int
    /// How many are lit, from the left.
    let lit: Int
    /// The notch at "now", drawn longer and in the accent.
    var head: Int?
    var majorEvery: Int?
    var height: CGFloat = 12
    /// Off while a finger is on it, so it keeps up with the drag.
    var ripples = true
    @State private var dropped = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == head ? Palette.accent : i < lit ? Palette.ink : Palette.unlit)
                    .frame(width: 2, height: dropped || reduceMotion ? length(i) : 2)
                    // every notch but the last carries the gap to its right, so both ends sit flush
                    .frame(maxWidth: i == count - 1 ? 2 : .infinity, alignment: .leading)
                    .animation(ripples && !reduceMotion
                        ? .spring(response: 0.34, dampingFraction: 0.68).delay(0.22 * Double(i) / Double(count)) : nil,
                        value: [lit, head ?? -1, dropped ? 1 : 0, majorEvery ?? 0])
            }
        }
        .frame(height: height, alignment: .top)
        .onAppear { dropped = true }
        .accessibilityHidden(true)
    }

    private func length(_ i: Int) -> CGFloat {
        if i == head { return height }
        guard let majorEvery else { return height * 0.66 }
        return height * (i.isMultiple(of: majorEvery) ? 0.8 : 0.46)
    }
}

/// The app icon's dial, small: twelve notches filled clockwise, with the accent on the one a run has
/// reached.
struct Dial: View {
    let fraction: Double
    var size: CGFloat = 15
    /// A finished run: the whole dial in the accent.
    var done = false

    var body: some View {
        let reached = min(Int(fraction * 12), 11)
        // shapes, because one Canvas on screen keeps some 115 MB of GPU memory
        ZStack {
            ForEach(0..<12, id: \.self) { i in
                Tick(turn: Double(i) / 12, pen: size * 0.1)
                    .stroke(done || i == reached ? Palette.accent : i < reached ? Palette.ink : Palette.dialUnlit,
                            style: StrokeStyle(lineWidth: size * 0.1, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .animation(.easeOut(duration: 0.3), value: reached)
        .animation(.easeOut(duration: 0.3), value: done)
    }
}

/// One notch of a round dial, pointing at `turn` of the way round from the top.
private struct Tick: Shape {
    let turn: Double
    let pen: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = rect.width / 2, angle = 2 * .pi * turn - .pi / 2
        var p = Path()
        p.move(to: CGPoint(x: c + c * 0.56 * cos(angle), y: c + c * 0.56 * sin(angle)))
        p.addLine(to: CGPoint(x: c + (c - pen / 2) * cos(angle), y: c + (c - pen / 2) * sin(angle)))
        return p
    }
}

/// The dial turning: something is working. It turns under Reduce Motion too, as a system spinner
/// does: only the brightness goes round, and a still one looks stuck.
struct WorkingDial: View {
    var size: CGFloat = 12

    var body: some View {
        Loop { WorkingDialView(size: size) }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private final class WorkingDialView: LoopView {
    private static let count = 8, step = 0.1

    init(size: CGFloat) {
        let bounds = CGRect(x: 0, y: 0, width: size, height: size), pen = size * 0.13
        super.init(layers: (0..<Self.count).map { i in
            let tick = CAShapeLayer()
            tick.frame = bounds
            tick.path = Tick(turn: Double(i) / Double(Self.count), pen: pen).path(in: bounds).cgPath
            tick.lineWidth = pen
            tick.lineCap = .round
            tick.strokeColor = .white
            tick.opacity = Self.brightness(of: i, at: 0)
            return tick
        })
    }

    private static func brightness(of tick: Int, at step: Int) -> Float { 0.97 - 0.1 * Float((step - tick + count) % count) }

    override func animate() {
        let turn = Double(Self.count) * Self.step
        for (i, tick) in loops.enumerated() where tick.animation(forKey: "turn") == nil {
            let brightness = CAKeyframeAnimation(keyPath: "opacity")
            brightness.values = (0..<Self.count).map { Self.brightness(of: i, at: $0) }
            brightness.calculationMode = .discrete
            brightness.duration = turn
            // counted from one clock, so every dial on screen turns together
            brightness.beginTime = (CACurrentMediaTime() / turn).rounded(.down) * turn
            brightness.repeatCount = .infinity
            brightness.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
            tick.add(brightness, forKey: "turn")
        }
    }
}

/// Four bars that dance while music plays and settle to dots when it stops. Like the working dial,
/// they keep going under Reduce Motion.
struct Bars: View {
    let playing: Bool
    var height: CGFloat = 12
    var color = Palette.ink

    var body: some View {
        Loop { BarsView(height: height) } update: { bars, environment in
            bars.color = color.resolve(in: environment).cgColor
            bars.playing = playing
        }
        .frame(width: BarsView.width(height: height), height: height)
        .opacity(playing ? 1 : 0.5)
        .animation(Motion.swap, value: playing)
        .accessibilityHidden(true)
    }
}

private final class BarsView: LoopView {
    private static let beats: [(low: CGFloat, high: CGFloat, seconds: Double)] = [
        (0.3, 0.75, 0.42), (0.45, 1, 0.34), (0.25, 0.85, 0.5), (0.35, 0.6, 0.38),
    ]
    private let height: CGFloat

    var color = CGColor.white {
        didSet { if color != oldValue { loops.forEach { $0.backgroundColor = color } } }
    }
    var playing = false {
        didSet {
            guard playing != oldValue else { return }
            if playing {
                loops.forEach { $0.removeAnimation(forKey: "beat") }
                animate()
            } else {
                settle()
            }
        }
    }

    static func width(height: CGFloat) -> CGFloat { 2 * 4 + 3 * height * 0.17 }

    init(height: CGFloat) {
        self.height = height
        super.init(layers: Self.beats.indices.map { i in
            let bar = CALayer()
            bar.frame = CGRect(x: CGFloat(i) * (2 + height * 0.17), y: (height - height * 0.17) / 2, width: 2, height: height * 0.17)
            bar.cornerRadius = 1
            bar.backgroundColor = .white
            return bar
        })
    }

    override func animate() {
        guard playing else { return }
        for (bar, beat) in zip(loops, Self.beats) where bar.animation(forKey: "beat") == nil {
            let dance = CABasicAnimation(keyPath: "bounds.size.height")
            dance.fromValue = height * beat.low
            dance.toValue = height * beat.high
            dance.duration = beat.seconds
            dance.autoreverses = true
            dance.repeatCount = .infinity
            dance.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dance.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            bar.add(dance, forKey: "beat")
        }
    }

    private func settle() {
        for bar in loops {
            let rest = CABasicAnimation(keyPath: "bounds.size.height")
            rest.fromValue = bar.presentation()?.bounds.height
            rest.duration = 0.3
            rest.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.add(rest, forKey: "beat")
        }
    }
}

/// One slow ring outwards, then a rest: something is waiting. Under Reduce Motion there is none.
struct Knock: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !reduceMotion {
            Loop { KnockView(size: size) }.frame(width: size, height: size)
        }
    }
}

private final class KnockView: LoopView {
    init(size: CGFloat) {
        let ring = CAShapeLayer()
        ring.frame = CGRect(x: 0, y: 0, width: size, height: size)
        ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
        ring.lineWidth = 1.5
        ring.strokeColor = NSColor(Palette.accent).cgColor
        ring.fillColor = nil
        ring.opacity = 0
        super.init(layers: [ring])
    }

    override func animate() {
        for ring in loops where ring.animation(forKey: "knock") == nil {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.7
            grow.toValue = 1.9
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.8
            fade.toValue = 0
            for part in [grow, fade] {
                part.beginTime = 0.9
                part.duration = 1.3
                part.timingFunction = CAMediaTimingFunction(name: .easeOut)
                part.fillMode = .backwards
            }
            let knock = CAAnimationGroup()
            knock.animations = [grow, fade]
            knock.duration = 2.2
            knock.repeatCount = .infinity
            knock.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            ring.add(knock, forKey: "knock")
        }
    }
}

/// Layers that repeat one small animation for as long as they show. macOS's window server plays it:
/// a SwiftUI animation that never ends redraws the whole notch from this app for every frame.
private class LoopView: NSView {
    let loops: [CALayer]

    init(layers: [CALayer]) {
        loops = layers
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layers.forEach { layer?.addSublayer($0) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Top down, as SwiftUI draws, or the dial turns backwards.
    override var isFlipped: Bool { true }

    /// Starts whatever is not running yet.
    func animate() {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { animate() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        loops.forEach { $0.contentsScale = window?.backingScaleFactor ?? 2 }
    }

    /// The notch takes the click, not its decoration.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct Loop<Content: LoopView>: NSViewRepresentable {
    let make: () -> Content
    var update: (Content, EnvironmentValues) -> Void = { _, _ in }

    func makeNSView(context: Context) -> Content { make() }
    func updateNSView(_ view: Content, context: Context) { update(view, context.environment) }
}
