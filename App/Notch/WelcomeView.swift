import AppKit
import NotchedCore
import SwiftUI

/// The tour. One panel whose parts change where they are: a title with the white button always in the
/// same corner, a row of marks that is in turn a ruler, a waveform and a ring round each agent, and a
/// line of text.
struct WelcomePanel: View {
    let welcome: Welcome
    let state: NotchState
    let setup: SetupMenu
    let send: (WelcomeAction) -> Void
    let setLength: (Int) -> Void

    private static let margin: CGFloat = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let step = welcome.step
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Slot(id: step.section) { StripLabel(step.section) }
                Spacer(minLength: state.geometry.notch.width)
                Slot(id: step.skipTitle, alignment: .trailing) {
                    if let title = step.skipTitle { QuietButton(title: title, color: Palette.secondary) { send(.skip) } }
                }
            }
            .frame(height: state.geometry.notch.height)
            .modifier(Arrive(order: 0))

            HStack {
                Slot(id: step.title) { title }
                Spacer(minLength: 12)
                WhiteButton(title: step.buttonTitle) { step == .move ? NSApp.terminate(nil) : send(.next) }
                    .disabled(step == .connecting)
            }
            .frame(height: 36)
            .padding(.top, 10)
            .modifier(Arrive(order: 1))

            row.frame(height: 30).padding(.top, 8)

            Slot(id: caption) {
                HStack(spacing: 5) {
                    Text(caption).foregroundStyle(Palette.secondary)
                    if case .agents(let shows) = step {
                        QuietButton(title: shows ? "Hide" : "Details", color: Palette.ink) { send(.toggleFiles) }
                    }
                }
            }
            .font(.label(13, .regular))
            .frame(height: 17)
            .padding(.top, 10)
            .modifier(Arrive(order: 2))

            if case .agents = step {
                Text("Saves short prompt and command excerpts on this Mac")
                    .font(.label(12, .regular))
                    .foregroundStyle(Palette.secondary)
                    .frame(height: WelcomeMetrics.fileRow)
            }

            if step == .agents(showingFiles: true) {
                FileList(paths: welcome.setup.paths).padding(.top, 8).transition(.blurReplace)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, Self.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.swap, value: step)
    }

    @ViewBuilder
    private var title: some View {
        switch welcome.step {
        case .focus: FocusFigure(minutes: state.focusLength.seconds / 60)
        case .music:
            HStack(spacing: 11) {
                Record()
                VStack(alignment: .leading, spacing: 1) {
                    Text("Night Drive").font(.label(15, .semibold))
                    Text("Example Artist").font(.label(13, .regular)).foregroundStyle(Palette.secondary)
                }
            }
        default: Text(welcome.step.title).font(.label(23, .semibold))
        }
    }

    private var caption: String {
        switch welcome.step {
        case .move: "Drag it out of the disk image, then open it from there"
        case .hello: ""
        case .focus: "Drag to set the minutes"
        case .music: "Control what’s playing, right from the notch"
        case .agents, .connecting: welcome.setup.offer
        case .connected(let run):
            welcome.setup.needsReviewInCodex(after: run) ? "In Codex, type /hooks and trust the Notched entries"
                : "Restart any agent that’s already open"
        case .ready: "Click the notch to open it. Move away to close"
        }
    }

    /// The marks, and what they are the marks of.
    private var row: some View {
        let width = state.activeRect.width - 2 * Self.margin
        // once the marks are nearly there
        let settled = Rise(delay: 0.24, reduceMotion: reduceMotion)
        return ZStack(alignment: .leading) {
            Marks(welcome: welcome, minutes: state.focusLength.seconds / 60, width: width, setLength: setLength)
            switch welcome.step {
            case .move:
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
                    GlyphIcon(.forward, size: 11).foregroundStyle(Palette.tertiary)
                    Image(nsImage: NSWorkspace.shared.icon(forFile: "/Applications")).resizable().frame(width: 30, height: 30)
                }
                .transition(settled)
            case .hello:
                ForEach(Array(["Focus", "Music", "Agents"].enumerated()), id: \.offset) { i, name in
                    Text(name).font(.label(13, .regular)).foregroundStyle(Palette.secondary)
                        // under its own marks, where the caption is on the other steps
                        .offset(x: Marks.column(i, width: width), y: 34)
                }
                .transition(settled)
            case .agents, .connecting, .connected:
                ForEach(Array(welcome.setup.agents.enumerated()), id: \.element) { i, tool in
                    Text(tool == .claude ? "Claude" : tool.name).font(.label(12, .semibold))
                        .offset(x: Marks.ring(i, width: width) + 22)
                }
                .transition(settled)
            case .ready:
                Toggle("Open at login", isOn: Binding(get: { setup.login == .on }, set: { _ in setup.toggleOpenAtLogin() }))
                    .toggleStyle(NotchSwitch())
                    .font(.label(13))
                    .disabled(setup.login == .unavailable)
                    .help(setup.login == .unavailable ? "Move Notched to Applications first" : "")
                    .transition(settled)
            case .focus, .music: EmptyView()
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

private extension Welcome.Step {
    /// The name beside the camera.
    var section: String {
        switch self {
        case .focus: "Focus"
        case .music: "Music"
        case .agents, .connecting, .connected: "Agents"
        case .move, .hello, .ready: ""
        }
    }

    var title: String {
        switch self {
        case .move: "Move Notched to Applications"
        case .hello: "Welcome to Notched"
        case .focus: "Focus"
        case .music: "Music"
        case .agents, .connecting: "See who needs you"
        case .connected: "Connected"
        case .ready: "You’re ready"
        }
    }

    /// Nil: an arrow to the next step.
    var buttonTitle: String? {
        switch self {
        case .move: "Quit"
        case .agents, .connecting: "Connect"
        case .ready: "Done"
        case .hello, .focus, .music, .connected: nil
        }
    }

    var skipTitle: String? {
        switch self {
        case .hello: "Skip"
        case .move, .agents: "Not now"
        case .focus, .music, .connecting, .connected, .ready: nil
        }
    }
}

/// The row of marks. There are always the same ones, so each step's drawing grows out of the last one's.
private struct Marks: View {
    let welcome: Welcome
    let minutes: Int
    let width: CGFloat
    let setLength: (Int) -> Void

    private static let count = 41
    private static let height: CGFloat = 30

    /// What the marks draw. A change of it is what moves them.
    private enum Scene {
        case gathered, trio, ruler, wave, rings, turning, closed, folded
    }

    private struct Mark {
        var x: CGFloat, y: CGFloat = 15
        var length: CGFloat = 0
        var tilt = 0.0
        var color = Palette.unlit
        var opacity = 0.0
        var delay = 0.0
    }

    @State private var arrived = false
    @State private var finger = TapeFinger()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var agents: [AgentTool] { welcome.setup.agents }

    private var scene: Scene {
        guard arrived else { return .gathered }
        return switch welcome.step {
        case .hello: .trio
        case .focus: .ruler
        case .music: .wave
        case .agents: .rings
        case .connecting: .turning
        case .connected: .closed
        case .move, .ready: .folded
        }
    }

    /// Where the first, second or third feature starts on the welcome step.
    static func column(_ i: Int, width: CGFloat) -> CGFloat { CGFloat(i) * (width - 96) / 2 }
    /// The centre of an agent's ring.
    static func ring(_ i: Int, width: CGFloat) -> CGFloat { 14 + CGFloat(i) * (width - 8) / 4 }

    var body: some View {
        let scene = scene
        ZStack {
            drawing(of: scene)
                // under Reduce Motion each step's drawing is a new one, which fades in over the last
                .id(reduceMotion ? scene : nil)
                .transition(.opacity)
                .animation(reduceMotion ? .easeInOut(duration: 0.25) : nil, value: scene)
            if scene == .ruler {
                DialInput(moved: { points in
                    let under = finger.move(points, pitch: width / CGFloat(Self.count - 1), from: minutes, in: NotchState.dialRange)
                    if under != minutes { setLength(under) }
                }, ended: {
                    withAnimation(reduceMotion ? nil : Motion.swap) { finger.lift() }
                }, clicked: { setLength(minutes + $0) })
                .help("Drag or scroll to set the length")
            }
        }
        .frame(width: width, height: Self.height)
        .onChange(of: minutes) { finger.follow(minutes) }
        .onAppear { arrived = true }
        .accessibilityHidden(true)
    }

    private func drawing(of scene: Scene) -> some View {
        ZStack {
            ForEach(0..<Self.count, id: \.self) { i in
                let mark = mark(i, in: scene)
                Capsule().fill(mark.color)
                    .frame(width: 2, height: mark.length)
                    .modifier(Repeating(isOn: scene == .wave, squeeze: 0.45, animation:
                        .easeInOut(duration: 0.55 + Double(i * 7 % 5) * 0.13).repeatForever(autoreverses: true)))
                    // a light that runs round the ring
                    .modifier(Repeating(isOn: scene == .turning, dim: 0.3, animation:
                        .linear(duration: 1).repeatForever(autoreverses: false).delay(Double(i % 10) / 10)))
                    .rotationEffect(.degrees(mark.tilt))
                    .opacity(mark.opacity)
                    .position(x: mark.x, y: mark.y)
                    .animation(reduceMotion ? nil : Motion.open.delay(mark.delay), value: scene)
            }
            ForEach(Array(AgentTool.allCases.enumerated()), id: \.element) { i, tool in
                logo(tool, place: i, in: scene)
            }
        }
    }

    private func mark(_ i: Int, in scene: Scene) -> Mark {
        let spread = Double(abs(i - Self.count / 2)) * 0.005
        // a fixed, made-up piece of music
        let sound = abs(sin(Double(i) * 1.7) * cos(Double(i) * 0.45 + 0.4))
        switch scene {
        case .gathered:
            return Mark(x: width / 2)
        case .trio:
            if i < 17 {
                return Mark(x: 1 + CGFloat(i) * 5.9, length: i == 8 ? 20 : i.isMultiple(of: 4) ? 13 : 8,
                            color: i == 8 ? Palette.accent : i.isMultiple(of: 4) ? Palette.secondary : Palette.dialUnlit, opacity: 1, delay: spread)
            }
            guard i < 34 else { return Mark(x: width, delay: spread) }
            return Mark(x: Self.column(1, width: width) + 1 + CGFloat(i - 17) * 5.9, length: 5 + 17 * sound,
                        color: i < 25 ? Palette.ink : Palette.dialUnlit, opacity: 1, delay: spread)
        case .ruler:
            let position = finger.position ?? Double(minutes), middle = Int(position.rounded())
            let place = i - Self.count / 2, minute = middle + place
            let isMajor = minute.isMultiple(of: 5)
            return Mark(x: width / 2 + (CGFloat(place) - (position - Double(middle))) * width / CGFloat(Self.count - 1),
                        length: place == 0 ? 20 : isMajor ? 13 : 8,
                        color: place == 0 ? Palette.accent : isMajor ? Palette.secondary : Palette.dialUnlit,
                        opacity: NotchState.dialRange.contains(minute) ? min(1, (1 - Double(abs(place)) / 21) * 2.6) : 0, delay: spread)
        case .wave:
            return Mark(x: 1 + CGFloat(i) * (width - 2) / CGFloat(Self.count - 1), length: 6 + 20 * sound,
                        color: i < 17 ? Palette.ink : Palette.dialUnlit, opacity: 1, delay: spread)
        case .rings, .turning, .closed:
            guard agents.indices.contains(i / 10) else { return Mark(x: width) }
            let place = i % 10, turn = Double(place) * 36, isClosed = scene == .closed && isConnected(agents[i / 10])
            return Mark(x: Self.ring(i / 10, width: width) + 14 * sin(turn * .pi / 180), y: 15 - 14 * cos(turn * .pi / 180),
                        // long enough to meet the next one
                        length: isClosed ? 9 : 4.5, tilt: turn + 90, color: scene == .rings ? Palette.dialUnlit : Palette.ink,
                        opacity: 1, delay: Double(place) * 0.008 + Double(i / 10) * 0.03)
        case .folded:
            // where they last were, or it would look like one more step
            var mark = mark(i, in: agents.isEmpty ? .wave : .rings)
            (mark.length, mark.opacity, mark.delay) = (0, 0, 0)
            return mark
        }
    }

    /// Codex's ring stays open while its hooks still wait for the user there.
    private func isConnected(_ tool: AgentTool) -> Bool {
        guard case .connected(let run) = welcome.step, agents.contains(tool) else { return false }
        return tool != .codex || !welcome.setup.needsReviewInCodex(after: run)
    }

    private func logo(_ tool: AgentTool, place: Int, in scene: Scene) -> some View {
        let home = Self.column(2, width: width) + 9 + CGFloat(place) * 26
        let ring = agents.firstIndex(of: tool).map { Self.ring($0, width: width) }
        let isRinged = [.rings, .turning, .closed].contains(scene)
        let isShown = scene == .trio || isRinged && ring != nil
        let isClosed = scene == .closed && isConnected(tool)
        return AgentMark(tool: tool, size: 18)
            .scaleEffect(scene == .trio ? 1 : isShown ? 0.86 : 0.6)
            .opacity(isShown ? 1 : 0)
            .background {
                Circle().strokeBorder(Palette.ink, lineWidth: 2).frame(width: 30, height: 30)
                    .opacity(isClosed ? 1 : 0)
                    .animation(isClosed ? .easeOut(duration: 0.3).delay(0.34) : .easeOut(duration: 0.15), value: isClosed)
            }
            .overlay {
                GlyphIcon(.check, size: 9, pen: 2.6).foregroundStyle(.black)
                    .frame(width: 13, height: 13)
                    .background(Circle().fill(Palette.ink))
                    .background(Circle().fill(.black).padding(-2))
                    .scaleEffect(isClosed ? 1 : 0.3)
                    .opacity(isClosed ? 1 : 0)
                    .offset(x: 11, y: 10)
                    .animation(isClosed ? Motion.open.delay(0.36) : .easeOut(duration: 0.15), value: isClosed)
            }
            .position(x: scene == .trio || scene == .ruler ? home : isRinged || scene != .gathered ? ring ?? home : (home + width / 2) / 2,
                      y: Self.height / 2)
            .animation(reduceMotion ? nil : Motion.open.delay(isShown && !isClosed ? 0.09 + Double(place) * 0.03 : 0), value: scene)
    }
}

/// What a mark does over and over. SwiftUI redraws the notch for each frame of it, which the app avoids
/// elsewhere, and which is fine for the seconds a step is up. As with the working dial, it goes on under
/// Reduce Motion.
private struct Repeating: ViewModifier {
    let isOn: Bool
    var squeeze = 1.0, dim = 1.0
    let animation: Animation
    @State private var isGoing = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(y: isGoing ? squeeze : 1)
            .opacity(isGoing ? dim : 1)
            .animation(isGoing ? animation : Motion.open, value: isGoing)
            .onAppear { isGoing = isOn }
            .onChange(of: isOn) { isGoing = isOn }
    }
}

/// One place in the panel. What it held blurs out upwards while the next thing comes in from below.
private struct Slot<ID: Hashable, Content: View>: View {
    let id: ID
    var alignment = Alignment.leading
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: alignment) {
            content.id(id).transition(Rise(delay: 0.1, reduceMotion: reduceMotion))
        }
        .animation(Motion.open, value: id)
    }
}

private struct Rise: Transition {
    /// Long enough for what was there to be gone.
    let delay: Double
    let reduceMotion: Bool
    /// Or SwiftUI puts a plain fade in its place under Reduce Motion, and the two texts cross.
    static let properties = TransitionProperties(hasMotion: false)

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .blur(radius: phase.isIdentity || reduceMotion ? 0 : 5)
            .offset(y: reduceMotion ? 0 : phase.value * -6)
            .animation(phase == .didDisappear ? .easeOut(duration: 0.12) : Motion.open.delay(delay), value: phase)
    }
}

/// The step's main action. An arrow in a circle that widens when the action has a name.
private struct WhiteButton: View {
    let title: String?
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Slot(id: title, alignment: .center) {
                if let title {
                    Text(title).font(.label(13, .semibold)).fixedSize().padding(.horizontal, 15)
                } else {
                    GlyphIcon(.onward, size: 15, pen: 2)
                }
            }
            .foregroundStyle(.black)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(minWidth: 36, minHeight: 36, maxHeight: 36)
            .background(Capsule().fill(Palette.ink))
            .contentShape(Capsule())
        }
        .buttonStyle(Touch())
        .fixedSize()
        .animation(Motion.open, value: title)
        .accessibilityLabel(title ?? "Next")
    }
}

private struct QuietButton: View {
    let title: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(title).foregroundStyle(color).contentShape(Rectangle().inset(by: -6)) }
            .buttonStyle(Touch(hoverScale: 1.03))
            .font(.label(13))
    }
}

/// The length of a focus, counting up to it once.
private struct FocusFigure: View {
    let minutes: Int
    @State private var counted = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Figure(minutes: counted)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.65)) { counted = Double(minutes) } }
            .onChange(of: minutes) { counted = Double(minutes) }
    }

    private struct Figure: View, Animatable {
        var minutes: Double

        nonisolated var animatableData: Double {
            get { minutes }
            set { minutes = newValue }
        }

        var body: some View { Text(Readout(wholeSeconds: Int(minutes.rounded()) * 60).text).font(.figure(42)) }
    }
}

/// Artwork for a song that does not exist.
private struct Record: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.fill)
            ForEach([15, 12.5, 10], id: \.self) { radius in
                Circle().strokeBorder(Palette.unlit, lineWidth: 1).frame(width: 2 * radius, height: 2 * radius)
            }
            Circle().fill(Palette.ink).frame(width: 12, height: 12)
            Circle().fill(.black).frame(width: 4, height: 4)
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }
}

/// The files the hooks go into, two to a line, and what else to know before agreeing.
private struct FileList: View {
    let paths: [String]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 0) {
                    ForEach(paths, id: \.self) { path in
                        Text(path).truncationMode(.middle).help(path).frame(height: WelcomeMetrics.fileRow)
                    }
                }
                Text("Each file is backed up before it changes").frame(height: WelcomeMetrics.fileRow)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .font(.label(11, .regular))
        .foregroundStyle(Palette.secondary)
    }
}

/// macOS draws its own switch grey in a panel that never takes the keyboard.
private struct NotchSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Spacer()
                Capsule().fill(isOn ? Palette.accent : Palette.unlit)
                    .frame(width: 40, height: 24)
                    .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(.white).padding(3) }
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1))
        .animation(Motion.swap, value: isOn)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}
