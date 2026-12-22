import AppKit
import NotchedCore
import SwiftUI

/// The root view. It fills the fixed canvas and draws one black shape hanging from the top edge,
/// sized by `state.activeRect`. Opening springs the shape out first and fades the content
/// in after it; closing fades the content out first. Views read `controller.state` and call
/// `controller.send`; they hold no timer or pointer state of their own.
struct NotchView: View {
    let controller: NotchController
    private enum AgentBadges { case working, review, both }

    var body: some View {
        let state = controller.state
        let rect = state.activeRect
        let isOpen = state.layout == .expanded
        ZStack(alignment: .top) {
            Color.black
            content(for: state)
                .id(state.layout)
                .transition(.asymmetric(
                    insertion: .blurFade.animation(.easeOut(duration: 0.28).delay(isOpen ? 0.1 : 0.06)),
                    removal: .blurFade.animation(.easeIn(duration: 0.1))))
        }
        .frame(width: rect.width, height: rect.height, alignment: .top)
        .clipShape(NotchShape(radius: isOpen ? 26 : 10))
        .offset(x: rect.midX - state.geometry.canvas.midX)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .animation(isOpen ? .spring(response: 0.42, dampingFraction: 0.74) : .spring(response: 0.3, dampingFraction: 0.95),
                   value: rect)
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
                    let badge: AgentBadges = rect.midX < state.geometry.notch.midX ? .working : .review
                    activity(page, state: state, badges: splitAgents ? badge : .both, compact: pages == [.timer, .agents])
                        .frame(width: rect.width, height: rect.height)
                        .overlay(alignment: .leading) {
                            if index > 0, sections[index - 1].rect.maxX == rect.minX {
                                Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 20)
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
            let accent = (state.countdown.phase ?? state.selection).accent
            Wings(notch: notch, width: size.width) {
                timerIndicator(state.countdown, done: state.layout == .alert, accent: accent)
            } trailing: {
                timerReadout(state.countdown, done: state.layout == .alert, accent: accent)
            }
        case .music:
            if let playing = state.media.nowPlaying {
                Wings(notch: notch, width: size.width) {
                    Waveform(playing: playing.isPlaying).font(.system(size: 13, weight: .semibold))
                } trailing: {
                    musicArtwork(playing)
                }
            }
        case .expanded:
            ExpandedPanel(state: state, artwork: controller.artwork, send: controller.send)
                .frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder
    private func activity(_ page: PanelPage, state: NotchState, badges: AgentBadges, compact: Bool) -> some View {
        switch page {
        case .timer:
            let done = state.ringing != nil
            let accent = (state.countdown.phase ?? state.selection).accent
            if compact {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 3) {
                        timerIndicator(state.countdown, done: done, accent: accent, size: 9)
                        timerReadout(state.countdown, done: done, accent: accent, size: 11)
                    }
                    .fixedSize()
                    timerReadout(state.countdown, done: done, accent: accent, size: 11)
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
            } else {
                HStack(spacing: 6) {
                    timerIndicator(state.countdown, done: done, accent: accent)
                    timerReadout(state.countdown, done: done, accent: accent)
                }
            }
        case .agents:
            let working = state.agents.visible.filter { $0.status == .working }.count
            let review = state.agents.toReview
            let reviewStatus = (review.first { $0.status.needsInput } ?? review.first)?.status ?? .done
            HStack(spacing: compact ? 8 : 12) {
                if badges != .review {
                    agentCount(working, status: .working, label: "working", compact: compact)
                }
                if badges != .working {
                    agentCount(review.count, status: reviewStatus, label: "to review",
                               pulsing: !state.agents.attention.isEmpty, compact: compact)
                }
            }
            .padding(.trailing, compact ? 8 : 0)
        case .music:
            if let playing = state.media.nowPlaying {
                HStack(spacing: 6) {
                    musicArtwork(playing, size: 26)
                    Waveform(playing: playing.isPlaying).font(.system(size: 11, weight: .semibold))
                }
            }
        }
    }

    @ViewBuilder
    private func timerIndicator(_ countdown: Countdown, done: Bool, accent: Color, size: CGFloat = 15) -> some View {
        if done {
            PulsingDot(color: accent, size: size * 0.6)
        } else {
            ClockText(countdown: countdown) { now in
                ProgressRing(fraction: countdown.fractionRemaining(at: now), accent: accent).frame(width: size, height: size)
            }
        }
    }

    private func timerReadout(_ countdown: Countdown, done: Bool, accent: Color, size: CGFloat = 13) -> some View {
        ClockText(countdown: countdown) { now in
            Text(done ? "Done" : countdown.readout(at: now).text)
                .font(.system(size: size, weight: .semibold).monospacedDigit())
                .foregroundStyle(done ? accent : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .opacity(countdown.isPaused ? 0.45 : 1)
    }

    private func musicArtwork(_ playing: NowPlaying, size: CGFloat = 18) -> some View {
        Artwork(image: controller.artwork.image(for: playing.track.artwork), player: playing.player, size: size, corner: 4)
    }

    private func agentCount(_ count: Int, status: AgentStatus, label: String, pulsing: Bool = false, compact: Bool) -> some View {
        let color = count == 0 ? .white.opacity(0.4) : status.color
        let size: CGFloat = compact ? 10 : 12
        return HStack(spacing: compact ? 3 : 5) {
            if status == .working, count > 0 {
                Spinner(color: color).frame(width: size - 2, height: size - 2)
            } else if pulsing {
                PulsingGlyph(status: status).scaleEffect(size / 16).frame(width: size, height: size)
            } else {
                Image(systemName: status.symbol)
                    .font(.system(size: size - 2, weight: .bold))
                    .frame(width: size, height: size)
            }
            Text(count, format: .number)
                .font(.system(size: compact ? 11 : 12, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) \(label)")
    }
}

extension Phase {
    var accent: Color {
        switch self {
        case .focus: Color(red: 1, green: 0.42, blue: 0.34)
        case .rest: Color(red: 0.26, green: 0.84, blue: 0.55)
        case .custom: Color(white: 0.9)
        }
    }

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

extension AgentStatus {
    var color: Color {
        switch self {
        case .working: Color(red: 0.5, green: 0.74, blue: 1)
        case .permission, .question: Color(red: 1, green: 0.65, blue: 0.2)
        case .done: Color(red: 0.32, green: 0.86, blue: 0.5)
        case .failed: Color(red: 1, green: 0.36, blue: 0.36)
        }
    }

    var symbol: String {
        switch self {
        case .working: "circle.dotted"
        case .permission: "hand.raised.fill"
        case .question: "questionmark"
        case .done: "checkmark"
        case .failed: "exclamationmark"
        }
    }
}

extension AgentSession {
    /// what the agent is doing or waiting for
    var detail: String {
        switch status {
        case .working: toolDetail ?? toolName.map { "Using \($0)" } ?? promptPreview ?? "Working"
        case .permission: toolDetail ?? toolName.map { "Allow \($0)?" } ?? "Needs permission"
        case .question: toolName == "ExitPlanMode" ? "Plan to review" : "Has a question"
        case .done: promptPreview ?? "Completed"
        case .failed: "Failed"
        }
    }

    func elapsed(at now: Instant) -> String {
        let minutes = Int(since.duration(to: now).components.seconds / 60)
        if minutes < 1 { return "now" }
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
    }
}

private extension Countdown {
    var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }
}

/// Opacity, blur and a small lift, for content that appears after the shape has moved.
private struct BlurFade: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).blur(radius: hidden ? 6 : 0).offset(y: hidden ? -6 : 0)
    }
}

private extension AnyTransition {
    static var blurFade: AnyTransition { .modifier(active: BlurFade(hidden: true), identity: BlurFade(hidden: false)) }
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

/// Redraws its content on each whole-second boundary of a running countdown, so the readout flips
/// exactly on the second. Paused or idle content is drawn once.
private struct ClockText<Content: View>: View {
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

private struct ProgressRing: View {
    let fraction: Double
    let accent: Color

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.18), lineWidth: 2.4)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: fraction)
        }
    }
}

private struct PulsingDot: View {
    let color: Color
    var size: CGFloat = 9
    @State private var expanded = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .background(
                Circle()
                    .fill(color.opacity(expanded ? 0 : 0.7))
                    .scaleEffect(expanded ? 3 : 1)
            )
            .onAppear {
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { expanded = true }
            }
    }
}

/// The open notch. A strip beside the camera names the phase; below it, the time and round
/// controls; at the bottom, the phase choices while idle, or progress while running.
private struct ExpandedPanel: View {
    let state: NotchState
    let artwork: ArtworkCache
    let send: (NotchEvent) -> Void

    private var isTyping: Bool { state.surface.mode == .editing }
    /// The phase on screen: the run's while one is going, otherwise the one Start would run.
    private var phase: Phase {
        switch state.countdown {
        case .running(let r): r.phase
        case .paused(let p): p.phase
        case .idle, .finished: state.selection
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                switch state.page {
                case .timer: modeLabel
                case .music: state.media.nowPlaying.map { PlayerLabel(player: $0.player) }
                case .agents: Label("Agents", accent: state.agents.tone?.color ?? .white.opacity(0.5), tinted: false)
                }
                Spacer(minLength: state.geometry.notch.width)
                if isTyping {
                    Text("minutes · ⏎").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.45))
                } else {
                    HStack(spacing: 4) {
                        if state.page == .music, let playing = state.media.nowPlaying, playing.player.savesToPlaylists {
                            SaveChip(saving: state.saving, send: send)
                        }
                        ForEach(state.pages.filter { $0 != state.page }, id: \.self) { page in
                            pageChip(page)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .frame(height: state.geometry.notch.height)

            switch state.page {
            case .timer: timerPage
            case .music where state.saving.isPicking:
                PlaylistPicker(saving: state.saving, send: send)
            case .music: state.media.nowPlaying.map { MusicPage(nowPlaying: $0, volume: state.media.volume, artwork: artwork, send: send) }
            case .agents: AgentList(state: state, send: send)
            }
        }
    }

    /// A chip for each other page: the timer, music (moving while it plays), agents with a count.
    @ViewBuilder
    private func pageChip(_ page: PanelPage) -> some View {
        Button { send(.showPage(page)) } label: {
            HStack(spacing: 5) {
                switch page {
                case .timer:
                    Image(systemName: "timer")
                case .music:
                    Waveform(playing: state.media.nowPlaying?.isPlaying == true)
                case .agents:
                    let tone = state.agents.tone ?? .working
                    if state.agents.attention.isEmpty {
                        Spinner(color: tone.color).frame(width: 9, height: 9)
                    } else {
                        PulsingDot(color: tone.color, size: 6)
                    }
                    Text("\(state.agents.visible.count)").monospacedDigit()
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(page == .agents ? (state.agents.tone ?? .working).color : .white.opacity(0.75))
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(.white.opacity(0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(page.title)
    }

    private var timerPage: some View {
        VStack(spacing: 0) {
            HStack {
                time
                Spacer()
                controls
            }
            .padding(.leading, 24)
            .padding(.trailing, 20)
            .frame(maxHeight: .infinity)

            footer
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
                .frame(height: 44)
        }
    }

    @ViewBuilder
    private var modeLabel: some View {
        if case .finished(let f) = state.countdown, !isTyping {
            Label(f.phase.doneText, accent: f.phase.accent, tinted: true)
        } else {
            Label(phase.name, accent: phase.accent, tinted: false)
        }
    }

    @ViewBuilder
    private var time: some View {
        let font = Font.system(size: 50, weight: .light, design: .rounded).monospacedDigit()
        switch state.countdown {
        case .running, .paused:
            ClockText(countdown: state.countdown) { now in
                Text(state.countdown.readout(at: now).text).font(font)
            }
        case .idle, .finished:
            Group {
                if isTyping {
                    HStack(alignment: .center, spacing: 2) {
                        if state.entry.minutes > 0 { Text("\(state.entry.minutes)") }
                        Caret(color: phase.accent)
                        Text(state.entry.minutes > 0 ? ":00" : "0:00").foregroundStyle(.white.opacity(0.28))
                    }
                } else {
                    Text(Readout(wholeSeconds: state.startable?.seconds ?? 0).text)
                        .foregroundStyle(state.startable == nil ? .white.opacity(0.28) : .white)
                }
            }
            .font(font)
            .contentShape(Rectangle())
            .onTapGesture { send(.select(.custom)) }
            .help("Click and type minutes. Return starts, Esc closes.")
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 10) {
            switch state.countdown {
            case .running:
                RoundButton(symbol: "arrow.counterclockwise", help: "Reset") { send(.timer(.reset)) }
                RoundButton(symbol: "pause.fill", prominent: true, help: "Pause") { send(.timer(.pause)) }
            case .paused:
                RoundButton(symbol: "arrow.counterclockwise", help: "Reset") { send(.timer(.reset)) }
                RoundButton(symbol: "play.fill", prominent: true, help: "Resume") { send(.timer(.resume)) }
            case .idle, .finished:
                RoundButton(symbol: "play.fill", prominent: true, help: "Start") { send(.timer(.start)) }
                    .disabled(state.startable == nil)
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch state.countdown {
        case .running, .paused:
            ClockText(countdown: state.countdown) { now in
                let left = state.countdown.remaining(at: now)
                HStack(spacing: 14) {
                    ProgressBar(done: 1 - state.countdown.fractionRemaining(at: now), accent: phase.accent)
                    Text(state.countdown.isPaused ? "Paused" : "ends \(Date.now.addingTimeInterval(Double(left.components.seconds)).formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 8)
            }
        case .idle, .finished:
            HStack(spacing: 4) {
                ForEach(Phase.choices, id: \.self) { choice in
                    Chip(title: choice.name, detail: detail(for: choice), selected: state.selection == choice) {
                        send(.select(choice))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// The minutes shown beside a choice's name.
    private func detail(for choice: Phase) -> String? {
        state.duration(of: choice).map { "\($0.seconds / 60)" }
    }
}

private struct Label: View {
    let text: String
    let accent: Color
    let tinted: Bool

    init(_ text: String, accent: Color, tinted: Bool) {
        self.text = text
        self.accent = accent
        self.tinted = tinted
    }

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(accent).frame(width: 6, height: 6)
            Text(text).foregroundStyle(tinted ? accent : .white.opacity(0.62))
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .fixedSize()
    }
}

private struct Caret: View {
    let color: Color
    @State private var visible = true

    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(color)
            .frame(width: 2, height: 38)
            .opacity(visible ? 1 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.5).repeatForever()) { visible = false }
            }
    }
}

private struct ProgressBar: View {
    let done: Double
    let accent: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule().fill(accent).frame(width: proxy.size.width * min(max(done, 0), 1))
            }
        }
        .frame(height: 3)
        .animation(.linear(duration: 1), value: done)
    }
}

struct RoundButton: View {
    let symbol: String
    var prominent = false
    var diameter: CGFloat = 40
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: diameter * 0.375, weight: .semibold))
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(prominent ? .white : .white.opacity(0.12)))
                .foregroundStyle(prominent ? .black : .white)
                .opacity(isEnabled ? 1 : 0.25)
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .help(help)
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct Chip: View {
    let title: String
    let detail: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                if let detail { Text(detail).opacity(0.55) }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Capsule().fill(.white.opacity(selected ? 0.13 : 0)))
            .foregroundStyle(.white.opacity(selected ? 1 : 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A turning arc: agents are working.
private struct Spinner: View {
    let color: Color
    @State private var turned = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(turned ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { turned = true }
            }
    }
}

/// An agent's status glyph in a pulsing disc, for the callout wings.
private struct PulsingGlyph: View {
    let status: AgentStatus
    @State private var expanded = false

    var body: some View {
        Image(systemName: status.symbol)
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(.black)
            .frame(width: 16, height: 16)
            .background(Circle().fill(status.color))
            .background(
                Circle()
                    .fill(status.color.opacity(expanded ? 0 : 0.6))
                    .scaleEffect(expanded ? 2.2 : 1)
            )
            .onAppear {
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { expanded = true }
            }
    }
}

private struct AgentList: View {
    let state: NotchState
    let send: (NotchEvent) -> Void

    var body: some View {
        let sessions = state.agents.visible
        if sessions.isEmpty {
            Text("No agents running")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let groups = [
                ("Needs You", sessions.filter { $0.status.needsInput }),
                ("Working", sessions.filter { $0.status == .working }),
                ("Completed", sessions.filter { $0.status.isFinished }),
            ].filter { !$0.1.isEmpty }
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(groups.indices, id: \.self) { index in
                            let (title, rows) = groups[index]
                            if index > 0 {
                                Divider().overlay(.white.opacity(0.12)).padding(.vertical, 5)
                            }
                            HStack {
                                Text(title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.52))
                                    .accessibilityAddTraits(.isHeader)
                                Spacer()
                                if rows.first?.status.isFinished == true {
                                    Button("Clear") { send(.agentsFinishedCleared) }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.6))
                                        .help("Clear every completed turn")
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.top, 4)
                            ForEach(rows) { session in
                                AgentRow(session: session, now: .now,
                                         dismissable: session.status != .working && !state.agents.isDismissed(session),
                                         open: { send(.agentActivated(session.id)) },
                                         dismiss: { send(.agentDismissed(session.id)) })
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.never)
            }
            .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 9)
            .padding(.bottom, 9)
        }
    }
}

private struct AgentRow: View {
    let session: AgentSession
    let now: Instant
    let dismissable: Bool
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            row
            if dismissable {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 20, height: 20)
                        .background(.white.opacity(0.1), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PressScale())
                .help("Clear this notification")
                .padding(.trailing, 6)
            }
        }
    }

    private var row: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(session.status.color)
                    if session.status == .working {
                        Spinner(color: .black.opacity(0.8)).frame(width: 12, height: 12)
                    } else {
                        Image(systemName: session.status.symbol)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black.opacity(0.8))
                    }
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(session.project)
                            .font(.system(size: 13, weight: .semibold))
                            .layoutPriority(1)
                        if let branch = session.branch {
                            SwiftUI.Label(branch, systemImage: "arrow.triangle.branch")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.52))
                        }
                    }
                    Text(session.detail)
                        .font(.system(size: 11, design: session.status == .permission && session.toolDetail != nil ? .monospaced : .default))
                        .foregroundStyle(.white.opacity(0.62))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

                if session.status.needsInput, session.host != nil {
                    Text("Open")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.14), in: Capsule())
                } else {
                    Text("\(session.id.tool.name) · \(session.elapsed(at: now))")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.48))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .help("Bring this agent's app to the front")
    }
}
