import AppKit
import SwiftUI

/// A tape of minutes that slides under a fixed notch: drag it, or scroll over it with two fingers or
/// a wheel. The number under the accent is the length.
struct DurationDial: View {
    let minutes: Int
    let range: ClosedRange<Int>
    let set: (Int) -> Void

    static let height: CGFloat = 30
    /// The distance between two minutes.
    static let pitch: CGFloat = 7

    /// Where the tape is while a finger is on it, between minutes. Nil: at rest on `minutes`.
    @State private var position: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Tape(position: position ?? Double(minutes), range: range)
            // A preset or a settling finger glides; a moving finger is followed exactly.
            .animation(position == nil && !reduceMotion ? Motion.swap : nil, value: position ?? Double(minutes))
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                       .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .overlay(DialInput(moved: move, ended: { position = nil }))
            // set from elsewhere, such as a preset
            .onChange(of: minutes) { if let position, Int(position.rounded()) != minutes { self.position = nil } }
            .frame(height: Self.height)
            .help("Drag or scroll to set the length")
            .accessibilityElement()
            .accessibilityLabel("Length")
            .accessibilityValue("\(minutes) minute\(minutes == 1 ? "" : "s")")
            .accessibilityAdjustableAction { set(minutes + ($0 == .increment ? 1 : -1)) }
    }

    /// Slides the tape by `points`; to the left is longer.
    private func move(_ points: CGFloat) {
        let next = min(max((position ?? Double(minutes)) - points / Self.pitch,
                           Double(range.lowerBound)), Double(range.upperBound))
        position = next
        if Int(next.rounded()) != minutes { set(Int(next.rounded())) }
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
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: 2, height: major ? 10 : 6), cornerRadius: 1),
                             with: .color(major ? Palette.secondary : Palette.unlit))
                if major {
                    context.draw(Text("\(minute)").font(.label(9).monospacedDigit()).foregroundStyle(Palette.tertiary),
                                 at: CGPoint(x: x, y: DurationDial.height - 6))
                }
            }
            context.fill(Path(roundedRect: CGRect(x: middle - 1.5, y: 0, width: 3, height: 15), cornerRadius: 1.5),
                         with: .color(Palette.accent))
        }
    }
}

/// SwiftUI has no scroll-wheel gesture, so one AppKit view takes both the scroll and the drag.
private struct DialInput: NSViewRepresentable {
    let moved: (CGFloat) -> Void
    let ended: () -> Void

    func makeNSView(context: Context) -> DialInputView { DialInputView() }

    func updateNSView(_ view: DialInputView, context: Context) {
        view.moved = moved
        view.ended = ended
    }
}

final class DialInputView: NSView {
    var moved: (CGFloat) -> Void = { _ in }
    var ended: () -> Void = {}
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
        if delta != 0 { moved(event.hasPreciseScrollingDeltas ? delta : delta.signum * DurationDial.pitch) }
        let momentumOver = event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled)
        let fingersUp = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        if momentumOver || fingersUp || !event.hasPreciseScrollingDeltas { ended() }
    }
}

private extension CGFloat {
    var signum: CGFloat { self > 0 ? 1 : self < 0 ? -1 : 0 }
}
