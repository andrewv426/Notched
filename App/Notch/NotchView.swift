import AppKit
import NotchedCore
import SwiftUI

/// The root view. It fills the fixed canvas and draws one black shape hanging from the top edge,
/// sized by `state.activeRect`. Opening springs the shape out first and brings the content in after
/// it; closing fades the content out first. Views read `controller.state` and call
/// `controller.send`; they hold no timer or pointer state of their own.
struct NotchView: View {
    let controller: NotchController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = controller.state
        let rect = state.activeRect
        let isOpen = state.layout == .expanded
        // closed, the shape swells a little under the pointer to say it can be clicked
        let swell: CGFloat = !isOpen && state.capturesPointer && !reduceMotion ? 3 : 0
        ZStack(alignment: .top) {
            Color.black
            content(for: state)
                .id(state.layout)
                .transition(.asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.2).delay(isOpen ? 0 : 0.08)),
                    removal: .opacity.animation(.easeIn(duration: 0.1))))
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.swap, value: state.layout)
        .frame(width: rect.width + 2 * swell, height: rect.height + swell, alignment: .top)
        .clipShape(NotchShape(radius: isOpen ? 28 : 10))
        .offset(x: rect.midX - state.geometry.canvas.midX)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Palette.ink)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : isOpen ? Motion.open : Motion.close, value: rect)
        .animation(reduceMotion ? nil : Motion.touch, value: swell)
        .contextMenu {
            if state.media.nowPlaying != nil {
                Button("Stop Playback") { controller.send(.media(.stop)) }
            }
            Button("Quit Notched") { NSApp.terminate(nil) }
        }
    }

    @ViewBuilder
    private func content(for state: NotchState) -> some View {
        let notch = state.geometry.notch.size
        let bounds = state.activeRect
        let size = bounds.size
        switch state.layout {
        case .dormant:
            Color.clear.frame(width: 0, height: 0)
        case .peek, .callout, .combined:
            let pages = state.activityPages
            let sections = state.geometry.activitySections(for: pages)
            let splitAgents = sections.count > pages.count
            ZStack(alignment: .topLeading) {
                ForEach(sections.indices, id: \.self) { index in
                    let (page, rect) = sections[index]
                    let compact = pages == [.timer, .agents]
                    let part: AgentWing.Part = !splitAgents ? .both : rect.midX < state.geometry.notch.midX ? .working : .review
                    let leadingFlare: CGFloat = !compact && rect.minX == bounds.minX ? 8 : 0
                    let trailingFlare: CGFloat = !compact && rect.maxX == bounds.maxX ? 8 : 0
                    activity(page, state: state, part: part, compact: compact)
                        .padding(.leading, leadingFlare)
                        .padding(.trailing, trailingFlare)
                        .frame(width: rect.width, height: rect.height)
                        .overlay(alignment: .leading) {
                            if index > 0, sections[index - 1].rect.maxX == rect.minX {
                                Rectangle().fill(Palette.hairline).frame(width: 1, height: 14)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction {
                            controller.send(.pointerDown(CGPoint(x: rect.midX, y: rect.midY)))
                        }
                        .offset(x: rect.minX - bounds.minX)
                }
            }
            .id(pages)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        case .glance, .alert:
            Wings(notch: notch, width: size.width) {
                TimerDial(countdown: state.countdown, done: state.layout == .alert)
            } trailing: {
                TimerReadout(countdown: state.countdown, done: state.layout == .alert)
            }
        case .music:
            if let playing = state.media.nowPlaying {
                Wings(notch: notch, width: size.width) {
                    artwork(playing, size: 20)
                } trailing: {
                    Bars(playing: playing.isPlaying, height: 13)
                }
            }
        case .expanded:
            ExpandedPanel(state: state, artwork: controller.artwork, send: controller.send)
                .frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder
    private func activity(_ page: PanelPage, state: NotchState, part: AgentWing.Part, compact: Bool) -> some View {
        switch page {
        case .timer:
            let done = state.ringing != nil
            if compact {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        TimerDial(countdown: state.countdown, done: done, size: 12)
                        TimerReadout(countdown: state.countdown, done: done, size: 11)
                    }
                    .fixedSize()
                    TimerReadout(countdown: state.countdown, done: done, size: 11)
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        TimerDial(countdown: state.countdown, done: done, size: 14)
                        TimerReadout(countdown: state.countdown, done: done)
                    }
                    .fixedSize()
                    TimerReadout(countdown: state.countdown, done: done)
                }
            }
        case .agents:
            AgentWing(agents: state.agents, part: part)
                .padding(.trailing, compact ? 8 : 0)
        case .music:
            if let playing = state.media.nowPlaying {
                HStack(spacing: 8) {
                    artwork(playing, size: 20)
                    Bars(playing: playing.isPlaying, height: 12)
                }
            }
        case .status: EmptyView() // never in the closed notch
        }
    }

    private func artwork(_ playing: NowPlaying, size: CGFloat) -> some View {
        Artwork(image: controller.artwork.image(for: playing.track.artwork), player: playing.player, size: size, corner: 5)
    }
}

/// The straight top edge is flush with the screen; the bottom corners are rounded, and the top
/// corners flare outwards a little so the shape reads as the notch growing.
struct NotchShape: Shape {
    var flare: CGFloat = 8
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 4)
        let f = min(flare, rect.width / 8)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + f, y: rect.minY + f), control: CGPoint(x: rect.minX + f, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + f, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + f + r, y: rect.maxY), control: CGPoint(x: rect.minX + f, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - f - r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - f, y: rect.maxY - r), control: CGPoint(x: rect.maxX - f, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - f, y: rect.minY + f))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - f, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

/// Content either side of the camera: `leading` left of the cutout, `trailing` right of it.
private struct Wings<Leading: View, Trailing: View>: View {
    let notch: CGSize
    let width: CGFloat
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        let wing = (width - notch.width) / 2 - 8
        HStack(spacing: 0) {
            leading.frame(width: wing)
            Color.clear.frame(width: notch.width)
            trailing.frame(width: wing)
        }
        .padding(.horizontal, 8)
        .frame(height: notch.height)
    }
}

/// How far the run is, for the closed notch.
private struct TimerDial: View {
    let countdown: Countdown
    let done: Bool
    var size: CGFloat = 16

    var body: some View {
        if done {
            Dial(fraction: 1, size: size, done: true).background(Knock())
        } else {
            ClockText(countdown: countdown) { now in
                Dial(fraction: 1 - countdown.fractionRemaining(at: now), size: size)
            }
        }
    }
}

private struct TimerReadout: View {
    let countdown: Countdown
    let done: Bool
    var size: CGFloat = 13

    var body: some View {
        ClockText(countdown: countdown) { now in
            Text(done ? "Done" : countdown.readout(at: now).text)
                .font(.label(size, .semibold).monospacedDigit())
                .foregroundStyle(done ? Palette.accent : countdown.isPaused ? Palette.tertiary : Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

/// The agents' part of the closed notch: how many are working, and how many are waiting for you.
private struct AgentWing: View {
    enum Part { case working, review, both }
    let agents: AgentBoard
    let part: Part

    var body: some View {
        let working = agents.visible.filter { $0.status == .working }
        let review = agents.toReview
        HStack(spacing: 9) {
            if part != .review, !working.isEmpty || part == .working {
                count(working.count, "working", color: working.isEmpty ? Palette.tertiary : Palette.ink) {
                    if working.isEmpty { GlyphIcon(.agents, size: 12) } else { WorkingDial(size: 12) }
                }
            }
            if part != .working, let first = agents.attention.first ?? review.first {
                let calling = !agents.attention.isEmpty
                count(review.count, "to review", color: calling && first.status.wantsUser ? Palette.accent : Palette.ink) {
                    GlyphIcon(first.status.glyph, size: 13, pen: 1.9).background { if calling { Knock() } }
                }
            } else if part == .review, let one = working.first {
                AgentMark(tool: one.id.tool, size: 13).foregroundStyle(Palette.tertiary)
            }
        }
    }

    private func count(_ n: Int, _ label: String, color: Color, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 5) {
            icon()
            Text(n, format: .number)
                .font(.label(12, .semibold).monospacedDigit())
                .contentTransition(.numericText())
                .animation(Motion.swap, value: n)
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(n) \(label)")
    }
}

/// One slow ring outwards, then a rest: something is waiting.
struct Knock: View {
    @State private var out = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .stroke(Palette.accent, lineWidth: 1.5)
            .scaleEffect(out ? 1.9 : 0.7)
            .opacity(out ? 0 : 0.8)
            .onAppear {
                guard !reduceMotion else { return out = true }
                withAnimation(.easeOut(duration: 1.3).delay(0.9).repeatForever(autoreverses: false)) { out = true }
            }
    }
}

/// Redraws its content on each whole-second boundary of a running countdown, so the readout flips
/// exactly on the second. Paused or idle content is drawn once.
struct ClockText<Content: View>: View {
    let countdown: Countdown
    @ViewBuilder let content: (Instant) -> Content

    var body: some View {
        if let deadline = countdown.deadline {
            TimelineView(.periodic(from: Self.boundary(before: deadline), by: 1)) { _ in
                content(.now)
            }
        } else {
            content(.now)
        }
    }

    /// A recent past date a whole number of seconds before the deadline, so the schedule's grid
    /// lines up with the moments the rounded-up readout changes: with n.f seconds left, the next
    /// change is f seconds from now.
    private static func boundary(before deadline: Instant) -> Date {
        let fraction = Double(ContinuousClock.now.duration(to: deadline).components.attoseconds) / 1e18
        return Date.now.addingTimeInterval(fraction - 1)
    }
}

extension Countdown {
    var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }
}
