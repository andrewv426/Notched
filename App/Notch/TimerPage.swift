import NotchedCore
import SwiftUI

extension Phase {
    var name: String {
        switch self {
        case .focus: "Focus"
        case .rest: "Break"
        }
    }

    var doneText: String {
        switch self {
        case .focus: "Focus done"
        case .rest: "Break over"
        }
    }
}

private extension NotchState {
    /// The phase on screen: the run's while one is going, otherwise the one Start would run.
    var shownPhase: Phase { countdown.isActive ? countdown.phase ?? selection : selection }
}

struct TimerTitle: View {
    let state: NotchState

    var body: some View {
        if case .finished(let f) = state.countdown {
            StripLabel(f.phase.doneText, color: Palette.accent)
        } else {
            StripLabel(state.shownPhase.name)
        }
    }
}

/// The time and its controls; the dial that sets it, or the run as a ruler; and below, the phases and
/// presets, or when this one ends.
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

            ZStack {
                if state.countdown.isActive {
                    ruler.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 4)
                        .transition(.blurReplace)
                } else {
                    DurationDial(minutes: state.startable.seconds / 60, range: NotchState.dialRange) {
                        send(.setLength(minutes: $0))
                    }
                    .transition(.blurReplace)
                }
            }
            .frame(height: DurationDial.height)
            .padding(.bottom, 4)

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
            figure(Readout(wholeSeconds: state.startable.seconds).text, countsDown: false)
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
        }
    }

    @ViewBuilder
    private var ruler: some View {
        if let total = state.countdown.total {
            let ruler = Ruler(total)
            ClockText(countdown: state.countdown) { now in
                let reached = ruler.reached(by: total.duration - state.countdown.remaining(at: now))
                Notches(count: ruler.steps + 1, lit: reached, head: reached, majorEvery: ruler.majorEvery)
            }
        }
    }
}

/// The two phases as words, with a small notch in the accent before the chosen one, and the chosen
/// phase's preset lengths at the other end.
private struct PhasePicker: View {
    let state: NotchState
    let send: (NotchEvent) -> Void
    @Namespace private var mark

    var body: some View {
        HStack(spacing: 14) {
            ForEach(Phase.allCases, id: \.self) { choice in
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
                    }
                    .font(.label(12))
                    .foregroundStyle(selected ? Palette.ink : Palette.tertiary)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(Touch(hoverScale: 1.02))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ForEach(state.selection.presets, id: \.self) { minutes in
                    let selected = state.startable.seconds == minutes * 60
                    Button { send(.setLength(minutes: minutes)) } label: {
                        Text(minutes, format: .number)
                            .font(.label(12).monospacedDigit())
                            .foregroundStyle(selected ? Palette.ink : Palette.tertiary)
                            .frame(width: 30, height: 20)
                            .selectedInRow(selected)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(Touch(hoverScale: 1.06))
                    .help("\(minutes) minutes")
                    .accessibilityLabel("\(minutes) minutes")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .selectionBackground(Capsule())
        }
        .animation(Motion.swap, value: state.selection)
        .animation(Motion.swap, value: state.startable)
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
