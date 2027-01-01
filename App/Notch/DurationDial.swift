import AppKit
import NotchedCore
import SwiftUI

/// A tape of minutes that slides under a fixed notch: drag it, or scroll over it with two fingers or
/// a wheel. The number under the accent is the length. A finger meets a light detent at every fifth
/// minute, and the fives grow as they pass under the accent.
struct DurationDial: View {
    let minutes: Int
    let range: ClosedRange<Int>
    let set: (Int) -> Void

    static let height: CGFloat = 30
    /// The distance between two minutes.
    static let pitch: CGFloat = 7

    @State private var finger = TapeFinger()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let position = finger.position ?? Double(minutes)
        Tape(position: position, range: range)
            // A preset or a settling finger glides; a moving finger is followed exactly.
            .animation(finger.position == nil && !reduceMotion ? Motion.swap : nil, value: position)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                       .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .overlay(DialInput(moved: move, ended: { finger.lift() }, clicked: { set(minutes + $0) }))
            // set from elsewhere, such as a preset
            .onChange(of: minutes) { finger.follow(minutes) }
            .frame(height: Self.height)
            .help("Drag or scroll to set the length")
            .accessibilityElement()
            .accessibilityLabel("Length")
            .accessibilityValue("\(minutes) minute\(minutes == 1 ? "" : "s")")
            .accessibilityAdjustableAction { set(minutes + ($0 == .increment ? 1 : -1)) }
    }

    private func move(_ points: CGFloat) {
        let under = finger.move(points, pitch: Self.pitch, from: minutes, in: range)
        if under != minutes { set(under) }
    }
}

/// A finger on a tape of minutes.
struct TapeFinger {
    /// How far it has the tape, before the detents. Nil: the tape rests.
    private var travel: Double?

    /// Where the tape is, between minutes while the finger is on it.
    var position: Double? { travel.map(TapeDetent.position) }

    /// Slides it by `points`; to the left is longer. Returns the minute that is now under the notch.
    mutating func move(_ points: CGFloat, pitch: CGFloat, from minutes: Int, in range: ClosedRange<Int>) -> Int {
        let ends = (TapeDetent.travel(position: Double(range.lowerBound)), TapeDetent.travel(position: Double(range.upperBound)))
        let next = min(max((travel ?? TapeDetent.travel(position: Double(minutes))) - points / pitch, ends.0), ends.1)
        travel = next
        return Int(TapeDetent.position(travel: next).rounded())
    }

    mutating func lift() { travel = nil }

    /// Lets go when the length was set from elsewhere.
    mutating func follow(_ minutes: Int) {
        if let position, Int(position.rounded()) != minutes { travel = nil }
    }
}

private struct Tape: View, Animatable {
    var position: Double
    let range: ClosedRange<Int>

    nonisolated var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let middle = size.width / 2, pitch = DurationDial.pitch
            let reach = Int((middle / pitch).rounded(.up)) + 1
            let near = Int(position.rounded())
            for minute in max(range.lowerBound, near - reach)...max(range.lowerBound, min(range.upperBound, near + reach)) {
                let x = middle + (Double(minute) - position) * pitch
                let major = minute.isMultiple(of: 5)
                let grown = major ? TapeDetent.emphasis(distance: Double(minute) - position) : 0
                let width = 2 + grown
                context.fill(Path(roundedRect: CGRect(x: x - width / 2, y: 0, width: width, height: major ? 10 + 4 * grown : 6),
                                  cornerRadius: width / 2),
                             with: .color(major ? Palette.secondary : Palette.unlit))
                if major {
                    let number = Text("\(minute)").font(.label(9 + 4 * grown).monospacedDigit())
                        .foregroundStyle(Palette.tertiary.mix(with: Palette.ink, by: grown))
                    context.draw(number, at: CGPoint(x: x, y: DurationDial.height - 6 - grown))
                }
            }
            context.fill(Path(roundedRect: CGRect(x: middle - 1.5, y: 0, width: 3, height: 15), cornerRadius: 1.5),
                         with: .color(Palette.accent))
        }
    }
}

/// SwiftUI has no scroll-wheel gesture, so one AppKit view takes both the scroll and the drag.
struct DialInput: NSViewRepresentable {
    let moved: (CGFloat) -> Void
    let ended: () -> Void
    let clicked: (Int) -> Void

    func makeNSView(context: Context) -> DialInputView { DialInputView() }

    func updateNSView(_ view: DialInputView, context: Context) {
        view.moved = moved
        view.ended = ended
        view.clicked = clicked
    }
}

final class DialInputView: NSView {
    var moved: (CGFloat) -> Void = { _ in }
    var ended: () -> Void = {}
    /// A wheel's click, in minutes. It skips the detents: one click is always one minute.
    var clicked: (Int) -> Void = { _ in }
    private var lastX: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { lastX = event.locationInWindow.x }

    override func mouseDragged(with event: NSEvent) {
        moved(event.locationInWindow.x - lastX)
        lastX = event.locationInWindow.x
    }

    override func mouseUp(with event: NSEvent) { ended() }

    override func scrollWheel(with event: NSEvent) {
        let delta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        // A wheel clicks in lines, one minute each; a trackpad reports points.
        guard event.hasPreciseScrollingDeltas else {
            ended()
            if delta != 0 { clicked(delta > 0 ? -1 : 1) }
            return
        }
        if delta != 0 { moved(delta) }
        let momentumOver = event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled)
        let fingersUp = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        if momentumOver || fingersUp { ended() }
    }
}
