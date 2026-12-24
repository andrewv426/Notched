import NotchedCore
import SwiftUI

extension Phase {
    var name: String {
        switch self {
        case .focus: "Focus"
        case .rest: "Break"
        case .custom: "Custom"
        }
    }

    var doneText: String {
        switch self {
        case .focus: "Focus done"
        case .rest: "Break over"
        case .custom: "Time's up"
        }
    }
}

private extension NotchState {
    var isTyping: Bool { surface.mode == .editing }

    /// The phase on screen: the run's while one is going, otherwise the one Start would run.
    var shownPhase: Phase { countdown.isActive ? countdown.phase ?? selection : selection }
}

struct TimerTitle: View {
    let state: NotchState

    var body: some View {
        if case .finished(let f) = state.countdown, !state.isTyping {
            StripLabel(f.phase.doneText, color: Palette.accent)
        } else {
            StripLabel(state.shownPhase.name)
        }
    }
}

/// The time and its controls, the run as a ruler, and below it the phases, or when this one ends.
struct TimerPage: View {
    let state: NotchState
    let send: (NotchEvent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                time
                Spacer(minLength: 12)
                controls
            }
            .frame(maxHeight: .infinity)

            ruler.padding(.bottom, 8)

            ZStack(alignment: .leading) {
                if state.countdown.isActive {
                    RunFooter(state: state).transition(.blurReplace)
                } else {
                    PhasePicker(state: state, send: send).transition(.blurReplace)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 22)
            .padding(.bottom, 11)
        }
        .padding(.horizontal, 20)
        .animation(Motion.swap, value: state.countdown.isActive)
        .animation(Motion.swap, value: state.countdown.isPaused)
    }

    @ViewBuilder
    private var time: some View {
        if state.countdown.isActive {
            ClockText(countdown: state.countdown) { now in
                figure(state.countdown.readout(at: now).text, countsDown: true)
            }
            .opacity(state.countdown.isPaused ? 0.5 : 1)
        } else {
            Group {
                if state.isTyping {
                    HStack(alignment: .center, spacing: 3) {
                        if state.entry.minutes > 0 { figure("\(state.entry.minutes)", countsDown: false) }
                        Caret()
                        figure(state.entry.minutes > 0 ? ":00" : "0:00", countsDown: false).foregroundStyle(Palette.unlit)
                    }
                } else {
                    figure(Readout(wholeSeconds: state.startable?.seconds ?? 0).text, countsDown: false)
                        .foregroundStyle(state.startable == nil ? Palette.unlit : Palette.ink)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { send(.select(.custom)) }
            .help("Click and type minutes. Return starts, Esc closes.")
        }
    }

    private func figure(_ text: String, countsDown: Bool) -> some View {
        Text(text)
            .font(.figure(43))
            .lineLimit(1)
            .contentTransition(.numericText(countsDown: countsDown))
            .animation(Motion.swap, value: text)
    }

    /// One play button for the whole page: it morphs instead of being replaced.
    private var controls: some View {
        HStack(spacing: 10) {
            if state.countdown.isActive {
                RoundButton(help: "Reset", diameter: 34) { send(.timer(.reset)) } icon: { GlyphIcon(.reset, size: 15) }
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
            let (help, action): (String, TimerAction) = switch state.countdown {
            case .running: ("Pause", .pause)
            case .paused: ("Resume", .resume)
            case .idle, .finished: ("Start", .start)
            }
            RoundButton(help: help, prominent: true) { send(.timer(action)) } icon: { PlayPause(isPlaying: action == .pause) }
                .disabled(!state.countdown.isActive && state.startable == nil)
        }
    }

    @ViewBuilder
    private var ruler: some View {
        if let total = state.countdown.isActive ? state.countdown.total : state.startable {
            let ruler = Ruler(total)
            ClockText(countdown: state.countdown) { now in
                let reached = state.countdown.isActive
                    ? ruler.reached(by: total.duration - state.countdown.remaining(at: now)) : nil
                Notches(count: ruler.steps + 1, lit: reached ?? 0, head: reached, majorEvery: ruler.majorEvery)
            }
        } else {
            Notches(count: Ruler.blankCount, lit: 0)
        }
    }
}

private extension Ruler {
    /// Nothing typed yet: a plain row.
    static let blankCount = 51
}

/// The phases as plain words. A small notch in the accent sits before the chosen one and slides.
private struct PhasePicker: View {
    let state: NotchState
    let send: (NotchEvent) -> Void
    @Namespace private var mark

    var body: some View {
        HStack(spacing: 14) {
            ForEach(Phase.choices, id: \.self) { choice in
                let selected = state.selection == choice
                Button { send(.select(choice)) } label: {
                    HStack(spacing: 4) {
                        ZStack {
                            if selected {
                                Capsule().fill(Palette.accent).matchedGeometryEffect(id: "mark", in: mark)
                            }
                        }
                        .frame(width: 2, height: 10)
                        .padding(.trailing, 2)
                        Text(choice.name)
                        if let minutes = state.duration(of: choice).map({ $0.seconds / 60 }) {
                            Text(minutes, format: .number)
                                .monospacedDigit()
                                .foregroundStyle(selected ? Palette.secondary : Palette.tertiary)
                                .contentTransition(.numericText())
                        }
                    }
                    .font(.label(12))
                    .foregroundStyle(selected ? Palette.ink : Palette.tertiary)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(Touch(hoverScale: 1.02))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .animation(Motion.swap, value: state.selection)
    }
}

private struct RunFooter: View {
    let state: NotchState

    var body: some View {
        HStack {
            if state.countdown.isPaused {
                Text("Paused").foregroundStyle(Palette.accent)
            } else {
                let left = state.countdown.remaining(at: .now).components.seconds
                Text("Ends \(Date.now.addingTimeInterval(Double(left)).formatted(date: .omitted, time: .shortened))")
            }
            Spacer()
            if let next = state.upNext {
                Text("then \(next.phase.name) \(next.duration.seconds / 60)")
            }
        }
        .font(.label(12))
        .foregroundStyle(Palette.tertiary)
    }
}

private struct Caret: View {
    @State private var visible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(Palette.accent)
            .frame(width: 2, height: 34)
            .opacity(visible || reduceMotion ? 1 : 0.1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.5).repeatForever()) { visible = false }
            }
    }
}
