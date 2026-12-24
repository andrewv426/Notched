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
        DialFace(size: size) { i in
            done || i == reached ? Palette.accent : i < reached ? Palette.ink : Palette.dialUnlit
        }
        .animation(.easeOut(duration: 0.3), value: reached)
        .animation(.easeOut(duration: 0.3), value: done)
    }
}

/// The dial turning: agents are working.
struct WorkingDial: View {
    var size: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            face(at: 0)
        } else {
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                face(at: Int(context.date.timeIntervalSinceReferenceDate * 10) % 8)
            }
        }
    }

    private func face(at step: Int) -> some View {
        DialFace(count: 8, size: size) { i in Color(white: 0.97 - 0.1 * Double((step - i + 8) % 8)) }
    }
}

private struct DialFace: View {
    var count = 12
    let size: CGFloat
    let color: (Int) -> Color

    var body: some View {
        Canvas { context, canvas in
            let c = canvas.width / 2, pen = max(canvas.width * (count > 8 ? 0.1 : 0.13), 1.4)
            for i in 0..<count {
                let a = 2 * .pi * Double(i) / Double(count) - .pi / 2
                var notch = Path()
                notch.move(to: CGPoint(x: c + c * 0.56 * cos(a), y: c + c * 0.56 * sin(a)))
                notch.addLine(to: CGPoint(x: c + (c - pen / 2) * cos(a), y: c + (c - pen / 2) * sin(a)))
                context.stroke(notch, with: .color(color(i)), style: StrokeStyle(lineWidth: pen, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Four bars that dance while music plays and settle to dots when it stops.
struct Bars: View {
    let playing: Bool
    var height: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let beats: [(low: CGFloat, high: CGFloat, seconds: Double)] = [
        (0.3, 0.75, 0.42), (0.45, 1, 0.34), (0.25, 0.85, 0.5), (0.35, 0.6, 0.38),
    ]

    var body: some View {
        HStack(spacing: height * 0.17) {
            ForEach(Self.beats.indices, id: \.self) { i in
                Bar(beat: Self.beats[i], dancing: playing && !reduceMotion, still: playing ? Self.beats[i].high : 0.17)
            }
        }
        .frame(height: height)
        .opacity(playing ? 1 : 0.5)
        .animation(Motion.swap, value: playing)
        .accessibilityHidden(true)
    }

    private struct Bar: View {
        let beat: (low: CGFloat, high: CGFloat, seconds: Double)
        let dancing: Bool
        let still: CGFloat
        @State private var up = false

        var body: some View {
            GeometryReader { proxy in
                Capsule()
                    .frame(height: proxy.size.height * (dancing ? (up ? beat.high : beat.low) : still))
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 2)
            .onChange(of: dancing, initial: true) { _, dancing in
                withAnimation(dancing ? .easeInOut(duration: beat.seconds).repeatForever(autoreverses: true) : Motion.swap) {
                    up = dancing
                }
            }
        }
    }
}
