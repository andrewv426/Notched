import CoreGraphics

/// Everything that can happen to the app, from any source: views, mouse monitors, the panel's key
/// status, screen changes, the alarm. The only way to change `NotchState`.
public enum NotchEvent: Equatable, Sendable {
    /// Pointer position in global AppKit coordinates (`NSEvent.mouseLocation`). `dragging` is true
    /// while a mouse button is held, so dragging a window past the notch does not open it.
    case pointerMoved(CGPoint, dragging: Bool)
    case pointerDown(CGPoint)
    /// The panel resigned key (Cmd-Tab, a click in another app's window).
    case keyFocusLost

    /// A choice in the open notch: a focus length, the break, or Custom (which starts typing).
    /// Ignored while a timer runs or is paused.
    case select(Phase)
    case key(EntryKey)
    /// Timer controls. `.start` runs the selected phase, or the typed custom length.
    case timer(TimerAction)
    /// Starts a given length as a phase, ignored while a timer runs or is paused. The views start
    /// through `.timer(.start)`; this lets a script run a timer of a few seconds.
    case run(TimerDuration, Phase)

    /// The whole agent inbox as just read. A session missing from it is gone, so the same snapshot
    /// twice changes nothing.
    case agents([AgentSession])
    /// A row on the Agents page was clicked: it counts as dismissed, the notch closes, and the
    /// agent's app is asked to come forward.
    case agentActivated(AgentSessionID)
    /// A row's clear button: a finished turn leaves, a needs-input status stops taking the wings.
    case agentDismissed(AgentSessionID)
    /// Clear on the Agents page's Completed group: every finished turn leaves.
    case agentsFinishedCleared
    /// A chip in the open notch's top strip was clicked. The music page only while something plays.
    case showPage(PanelPage)

    /// What the media source says is playing now. Nil: nothing, anywhere.
    case nowPlaying(NowPlaying?)
    /// The Mac's output volume. Nil: the output device has no settable volume.
    case outputVolume(OutputVolume?)
    /// A transport button, the scrubber or the volume slider.
    case media(MediaAction)
    /// The save-to-playlist picker on the music page, offered while yt-rust plays.
    case playlist(PlaylistAction)
    /// yt-rust's answer to the link request with this id.
    case playlistReply(Int, LinkReply)

    /// The Mac's own counters and levels, as just read.
    case system(SystemReading)
    /// A figure on the Status page was clicked: show its chart and details.
    case showMetric(StatusMetric)
    /// Into the list of apps using the picked metric, or back out of it.
    case showUsage(Bool)
    /// Who is using it, as just read.
    case usage(UsageReading)

    case screensChanged(NotchGeometry)
    /// "Time has passed." Sent by the deadline alarm and on wake from sleep. It does nothing by
    /// itself; it exists to trigger the settle that follows every event.
    case tick
}

public enum EntryKey: Equatable, Sendable {
    case digit(Digit)
    case backspace
    /// Return: start the typed length and stop editing.
    case submit
    /// Esc: stop editing and close.
    case cancel
}

public enum TimerAction: Equatable, Sendable {
    case start, pause, resume, reset
}

/// What the open notch shows below the top strip.
public enum PanelPage: Equatable, Sendable {
    case timer
    case music
    case agents
    /// How the Mac itself is doing. Always there, but never in the closed notch.
    case status
}

/// one activity shown in the closed notch
public enum WingContent: Equatable, Sendable {
    /// A finished timer the user has not opened.
    case timerDone
    /// The most urgent unseen agent, and how many others need the user.
    case agentAttention(AgentSession, others: Int)
    /// A running or paused timer.
    case timer
    /// Music is playing, or was paused moments ago.
    case music
    /// Agents are working, or wait on input the user has already seen.
    case agentsBusy(count: Int)

    var page: PanelPage {
        switch self {
        case .timerDone, .timer: .timer
        case .agentAttention, .agentsBusy: .agents
        case .music: .music
        }
    }
}

/// The whole app as one value. `reduce` is the only mutator. Every side effect is a projection the
/// shell matches after each event (`layout`, `nextDeadline`, `wantsKeyFocus`, `capturesPointer`,
/// `ringing`, `statusPace`, `usageRequest`, `agents.focusRequest`, `media.request`, `saving.request`): there are no
/// effect values and no callbacks out of the domain, so replaying an event or reconciling twice
/// converges.
public struct NotchState: Equatable, Sendable {
    public private(set) var countdown: Countdown
    public private(set) var entry: DurationEntry
    public private(set) var surface: Surface
    public private(set) var geometry: NotchGeometry
    /// The phase the open notch offers to start. While a run is going it is that run's phase, and
    /// when a run finishes it moves on to the phase that follows.
    public private(set) var selection: Phase
    /// The focus length the break follows, and that follows the break.
    public private(set) var lastFocus: FocusLength
    /// The last custom length started. Nil until one is typed.
    public private(set) var custom: TimerDuration?
    public private(set) var agents: AgentBoard
    public private(set) var media: Media
    public private(set) var saving: PlaylistSave
    public private(set) var system: SystemStatus
    /// Chosen each time the notch opens: the page of whatever the wings showed (agents calling for
    /// the user, or music), otherwise the timer.
    public private(set) var page: PanelPage
    /// How tall the Agents page is below the notch. It fits the list when the page opens, then only
    /// grows: a row cleared under the pointer must not pull the panel out from under it.
    private var agentsBody: CGFloat = 0

    public init(geometry: NotchGeometry, now: Instant) {
        countdown = .idle
        entry = DurationEntry()
        surface = Surface(now: now)
        self.geometry = geometry
        selection = .focus(.fifty)
        lastFocus = .fifty
        custom = nil
        agents = AgentBoard(launchedAt: now)
        media = Media()
        saving = PlaylistSave()
        system = SystemStatus(now: now)
        page = .timer
    }

    /// Applies one event, then settles every time-based rule against `now`, in this order:
    /// countdown (and the phase that follows a run that just finished), surface, agents, media, then
    /// what opening and closing mean. Opening picks the page and acknowledges Done; only the opening
    /// counts, so a timer that finishes while the notch is already open still pulses once it closes.
    /// Neither opening nor closing clears an agent; only the user does.
    public mutating func reduce(_ event: NotchEvent, at now: Instant) {
        let wasOpen = surface.isOpen
        let wasListingAgents = wasOpen && page == .agents
        let before = countdown
        var clickedPage: PanelPage?
        switch event {
        case .pointerMoved(let p, let dragging):
            // A drag over the closed notch is someone moving a window, not asking for the timer.
            surface.pointerMoved(inside: isOnShape(p) && !(dragging && !surface.isOpen), at: now)
        case .pointerDown(let p):
            let inside = isOnShape(p)
            if inside, !wasOpen, layout.showsActivityStrip {
                clickedPage = geometry.activitySections(for: activityPages).first { _, rect in
                    p.x >= rect.minX && p.x < rect.maxX && p.y >= rect.minY && p.y <= rect.maxY
                }?.page
            }
            surface.pointerMoved(inside: inside, at: now)
            surface.pointerDown(inside: inside)
        case .keyFocusLost:
            surface.endEditing()
        case .select(let phase):
            guard countdown.acceptsNewDuration else { break }
            countdown.apply(.reset, at: now)
            selection = phase
            if phase == .custom {
                entry = DurationEntry()
                surface.beginEditing()
            } else {
                surface.endEditing()
            }
        case .key(let key):
            guard surface.mode == .editing else { break }
            switch key {
            case .digit(let d): entry.push(d)
            case .backspace: entry.popLast()
            case .submit: start(at: now)
            case .cancel: surface.close()
            }
        case .timer(.start): start(at: now)
        case .timer(.pause): countdown.apply(.pause, at: now)
        case .timer(.resume): countdown.apply(.resume, at: now)
        case .timer(.reset): countdown.apply(.reset, at: now)
        case .run(let d, let phase):
            guard countdown.acceptsNewDuration else { break }
            surface.endEditing()
            selection = phase
            countdown.apply(.reset, at: now)
            countdown.apply(.start(d, phase), at: now)
        case .agents(let snapshot):
            agents.replace(with: snapshot)
        case .agentActivated(let id):
            agents.activate(id, at: now)
            surface.close()
        case .agentDismissed(let id):
            agents.dismiss(id)
        case .agentsFinishedCleared:
            agents.clearFinished()
        case .showPage(let p):
            if surface.isOpen, p != .music || media.nowPlaying != nil {
                page = p
                if p == .timer { countdown.acknowledge() }
            }
        case .nowPlaying(let n):
            media.report(n, at: now)
        case .outputVolume(let v):
            media.setOutputVolume(v)
        case .media(let action):
            media.perform(action, at: now)
        case .playlist(let action):
            if surface.isOpen, page == .music { saving.perform(action, playing: media.nowPlaying) }
        case .playlistReply(let id, let reply):
            saving.receive(reply, for: id)
        case .system(let reading):
            system.report(reading, at: now)
        case .showMetric(let metric):
            system.show(metric)
        case .showUsage(let shows):
            if surface.isOpen, page == .status { system.showUsage(shows) }
        case .usage(let reading):
            system.report(reading, at: now)
        case .screensChanged(let g):
            geometry = g
        case .tick:
            break
        }
        countdown.settle(at: now)
        if case .running = before, case .finished(let f) = countdown {
            if case .focus(let length) = f.phase { lastFocus = length }
            selection = f.phase.next(lastFocus: lastFocus)
        }
        surface.settle(at: now)
        agents.settle(at: now)
        media.settle(at: now)
        // Custom with nothing typed is not a choice once typing ends.
        if selection == .custom, custom == nil, surface.mode != .editing { selection = .focus(lastFocus) }
        if surface.isOpen, !wasOpen {
            page = clickedPage ?? wings.first?.page ?? .timer
            if page == .timer { countdown.acknowledge() }
        }
        if page == .music, media.nowPlaying == nil { page = .timer }
        if !surface.isOpen || page != .status { system.showUsage(false) }
        saving.settle(showingMusic: surface.isOpen && page == .music, playing: media.nowPlaying)
        if surface.isOpen, page == .agents {
            agentsBody = max(AgentListMetrics.body(for: agents.groups), wasListingAgents ? agentsBody : 0)
        }
    }

    // MARK: Projections the shell reconciles

    /// all visible activities, ordered by which page a click opens
    public var wings: [WingContent] {
        let done = ringing != nil
        let hasTimer = done || countdown.isActive
        let visible = agents.visible
        let attention = agents.attention
        return [
            done ? .timerDone : nil,
            attention.first.map { .agentAttention($0, others: attention.count - 1) },
            countdown.isActive && !done ? .timer : nil,
            media.isShowing && (!hasTimer || visible.isEmpty) ? .music : nil,
            visible.isEmpty || !attention.isEmpty ? nil : .agentsBusy(count: visible.count),
        ].compactMap { $0 }
    }

    public var layout: NotchLayout {
        if surface.isOpen { return .expanded }
        let wings = wings
        if wings.count > 1 { return .combined }
        switch wings.first {
        case nil: return .dormant
        case .timerDone: return .alert
        case .agentAttention: return .callout
        case .timer: return .glance
        case .music: return .music
        case .agentsBusy: return .peek
        }
    }

    /// The shape's current rect on screen.
    public var activeRect: CGRect {
        let layout = layout
        if layout == .expanded {
            switch page {
            case .agents: return geometry.panel(body: agentsBody)
            case .status: return geometry.panel(body: NotchGeometry.Metrics.statusBody)
            case .timer, .music: break
            }
        }
        return layout.showsActivityStrip ? geometry.activityRect(for: activityPages) : geometry.activeRect(for: layout)
    }

    public var activityPages: [PanelPage] {
        let available = wings.map(\.page)
        return [.timer, .agents, .music].filter { available.contains($0) }
    }

    /// Whether a pointer position is on the shape. The top edge counts: a pointer pushed up into the
    /// notch rests at exactly `screenFrame.maxY`, which `CGRect.contains` treats as outside.
    func isOnShape(_ p: CGPoint) -> Bool {
        let r = activeRect
        return p.x >= r.minX && p.x < r.maxX && p.y >= r.minY && p.y <= r.maxY
    }

    /// The one wake-up the shell keeps armed: the earliest of the countdown's deadline, the
    /// surface's grace deadline, an agent's expiry and music's linger, gap or command timeout. When
    /// it fires, the shell sends `.tick`.
    public var nextDeadline: Instant? {
        [countdown.deadline, surface.deadline, agents.deadline, media.deadline].compactMap { $0 }.min()
    }

    /// The pages the open notch offers, in the order of their chips: the timer always, music while
    /// something plays, agents while any are listed, and the Mac's status always.
    public var pages: [PanelPage] {
        [.timer] + (media.nowPlaying == nil ? [] : [.music]) + (agents.visible.isEmpty ? [] : [.agents]) + [.status]
    }

    /// How often to read the Mac's counters.
    public var statusPace: StatusPace { surface.isOpen && page == .status ? .live : .background }

    /// The metric whose apps to keep reading. Nil, which is nearly always, reads none.
    public var usageRequest: StatusMetric? { system.usage?.metric }

    /// The panel is key exactly while the user is typing a custom length.
    public var wantsKeyFocus: Bool { surface.mode == .editing }

    /// `panel.ignoresMouseEvents = !capturesPointer`. The same rect as the click target, so the
    /// window takes clicks exactly where the black shape is and nowhere else on the menu bar.
    public var capturesPointer: Bool { surface.isPointerInside }

    /// Non-nil while a finished run should pulse. Once acknowledged it never comes back for the same
    /// run, so closing the notch again does not pulse again.
    public var ringing: Countdown.Finished? {
        if case .finished(let f) = countdown, !f.acknowledged { return f }
        return nil
    }

    /// The length a phase runs for. Nil only for Custom before anything was typed.
    public func duration(of phase: Phase) -> TimerDuration? {
        switch phase {
        case .focus(let length): length.duration
        case .rest: lastFocus.rest
        case .custom: custom
        }
    }

    /// What follows the current run. Nil when nothing runs, and after a custom run, which has no pair.
    public var upNext: (phase: Phase, duration: TimerDuration)? {
        guard countdown.isActive, let phase = countdown.phase, phase != .custom else { return nil }
        if case .focus(let length) = phase { return (.rest, length.rest) }
        return (.focus(lastFocus), lastFocus.duration)
    }

    /// What Start runs now: the length being typed, or the selected phase's.
    public var startable: TimerDuration? {
        surface.mode == .editing ? entry.duration : duration(of: selection)
    }

    /// Starts `startable`, committing a typed length as the custom one.
    mutating func start(at now: Instant) {
        if surface.mode == .editing {
            guard let typed = entry.duration else { return }
            custom = typed
            surface.endEditing()
        }
        guard let d = duration(of: selection), countdown.acceptsNewDuration else { return }
        countdown.apply(.start(d, selection), at: now)
    }
}
