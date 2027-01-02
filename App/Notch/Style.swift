import SwiftUI

/// The whole palette: white on black in a few strengths, and one accent. The accent marks where now
/// is (the notch a run has reached) and what is waiting for the user. Nothing else is coloured.
enum Palette {
    static let ink = Color(white: 0.97)
    static let secondary = Color(white: 0.64)
    static let tertiary = Color(white: 0.48)
    /// A notch not reached yet, an idle track.
    static let unlit = Color(white: 0.26)
    /// The same on the small dial, where a notch is barely two points long.
    static let dialUnlit = Color(white: 0.38)
    static let hairline = Color(white: 0.16)
    static let fill = Color(white: 0.13)
    static let fillHover = Color(white: 0.2)
    static let accent = Color(red: 1, green: 0.36, blue: 0.2)
}

enum Motion {
    static let open = Animation.spring(response: 0.44, dampingFraction: 0.76)
    static let close = Animation.spring(response: 0.32, dampingFraction: 0.95)
    /// Pages, selections, rows: anything that moves inside the open notch.
    static let swap = Animation.spring(response: 0.36, dampingFraction: 0.84)
    /// What gives way is gone before what replaces it, or a row sliding into its place, gets there.
    static let leave = Animation.easeOut(duration: 0.09)
    static func arrive(after delay: Double) -> Animation { swap.delay(delay) }
    /// A line or a glyph that is drawn rather than shown.
    static let draw = Animation.spring(response: 0.55, dampingFraction: 0.92)
    static let touch = Animation.spring(response: 0.22, dampingFraction: 0.7)
}

extension Font {
    static func label(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight) }

    /// Wide, light figures for the one number a page is about.
    static func figure(_ size: CGFloat, _ weight: Font.Weight = .light) -> Font {
        .system(size: size, weight: weight).width(.expanded).monospacedDigit()
    }
}

/// Content that arrives after the shape has sprung open. `order` staggers the parts top to bottom.
struct Arrive: ViewModifier {
    let order: Int
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(arrived ? 1 : 0)
            .offset(y: arrived || reduceMotion ? 0 : -8)
            .blur(radius: arrived || reduceMotion ? 0 : 5)
            .onAppear {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86).delay(0.03 + 0.04 * Double(order))) { arrived = true }
            }
    }
}

private struct SelectedBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// The fill that marks the selected item of a row. There is one, behind the whole row, so it glides
/// under the items between the old choice and the new one, not over them.
extension View {
    func selectedInRow(_ isSelected: Bool) -> some View {
        anchorPreference(key: SelectedBounds.self, value: .bounds) { isSelected ? $0 : nil }
    }

    func selectionBackground(_ shape: some Shape) -> some View {
        backgroundPreferenceValue(SelectedBounds.self) { selected in
            if let selected {
                GeometryReader { proxy in
                    let bounds = proxy[selected]
                    shape.fill(Palette.fill)
                        .frame(width: bounds.width, height: bounds.height)
                        .offset(x: bounds.minX, y: bounds.minY)
                }
            }
        }
    }
}

/// Which way the last page change went. A box, not state: a page on its way out draws with the
/// transition it was given when it came in, so it has to look the direction up when it leaves.
@MainActor
final class Travel {
    var forward = true
}

/// The page leaving and the page arriving slide the same way, as the tabs do.
struct PageSlide: Transition {
    let travel: Travel
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .blur(radius: phase.isIdentity || reduceMotion ? 0 : 6)
            .offset(x: reduceMotion ? 0 : -phase.value * (travel.forward ? 36 : -36))
    }
}

/// A line drawn from its start when it arrives, and carried off past its end when it leaves.
struct DrawnLine: Transition {
    // Reduce Motion would make this a fade. A hairline drawn in place moves nothing across the screen.
    static let properties = TransitionProperties(hasMotion: false)
    /// Outside the line, so that it starts where the text does.
    let margins: EdgeInsets
    var delay = 0.0

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .scaleEffect(x: phase.isIdentity ? 1 : 0, anchor: phase == .didDisappear ? .trailing : .leading)
            .animation(phase == .didDisappear ? .easeIn(duration: 0.14) : Motion.draw.delay(delay), value: phase)
            .padding(margins)
    }
}

/// Words that take the place of others: the old ones go first, and the new ones come into focus.
struct HandOver: Transition {
    /// Long enough for what was there to be out of the way.
    var delay = 0.07

    // it fades in place, as Reduce Motion would have it
    static let properties = TransitionProperties(hasMotion: false)

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .blur(radius: phase == .willAppear ? 4 : 0)
            .animation(phase == .didDisappear ? Motion.leave : Motion.arrive(after: delay), value: phase)
    }
}

/// Every control in the notch: grows a little under the pointer, gives when pressed.
struct Touch: ButtonStyle {
    var hoverScale: CGFloat = 1.06

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, hoverScale: hoverScale) }

    private struct Face: View {
        let configuration: Configuration
        let hoverScale: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .brightness(hovering && isEnabled ? 0.08 : 0)
                .scaleEffect(configuration.isPressed ? 0.92 : hovering && isEnabled ? hoverScale : 1)
                .animation(Motion.touch, value: configuration.isPressed)
                .animation(Motion.touch, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// A round control with one glyph. The prominent one is the page's main action.
struct RoundButton<Icon: View>: View {
    let help: String
    var prominent = false
    var diameter: CGFloat = 40
    let action: () -> Void
    @ViewBuilder let icon: Icon
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            icon
                .foregroundStyle(prominent ? .black : Palette.ink)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(prominent ? Palette.ink : Palette.fill))
                .opacity(isEnabled ? 1 : 0.25)
                .contentShape(Circle())
        }
        .buttonStyle(Touch())
        .help(help)
        .accessibilityLabel(help)
    }
}
