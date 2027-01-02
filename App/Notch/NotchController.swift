import AppKit
import NotchedCore
import Observation
import SwiftUI

/// What a run of the shell may touch. Production uses the defaults; a scripted test run turns
/// them off so it never reacts to the user's mouse.
struct ShellOptions {
    /// Mouse monitors, screen-change and wake observers.
    var followsRealInput = true
    /// Whether the panel may take the keyboard for a reply. A background test run never does: the user
    /// is typing in another app.
    var mayTakeKeyboard = true
    /// Whether clicking an agent row may bring another app to the front.
    var mayActivateApps = true
    /// Whether to read what is playing and the Mac's volume, and carry out media commands. A test
    /// run sends synthetic `.nowPlaying` events instead and never touches a player.
    var followsRealMedia = true
    /// Whether to read the Mac's own load, memory, power, storage and traffic, and which apps use
    /// them. A test run sends synthetic `.system` and `.usage` events instead, so its figures are known.
    var followsRealSystem = true
    /// Where T3 Code records its threads. A test run points it at its own database.
    var t3 = T3Store.standard(home: FileManager.default.homeDirectoryForCurrentUser)
    var t3Enabled = UserDefaults.standard.bool(forKey: "showT3Threads")
    var saveT3Access: @MainActor (Bool) -> Void = { UserDefaults.standard.set($0, forKey: "showT3Threads") }
    /// Where agent hooks write. A test run points it at its own directory.
    var agentInbox = AgentInboxPath.directory(environment: ProcessInfo.processInfo.environment,
                                              home: FileManager.default.homeDirectoryForCurrentUser)
    /// Local socket for inline agent replies. Nil in tests so they never open the user's real socket.
    var agentReplySocket: String? = AgentReplySocket.defaultPath(environment: ProcessInfo.processInfo.environment,
                                                                 home: FileManager.default.homeDirectoryForCurrentUser)
    /// Shows a dialog of the right-click menu and returns the button pressed. A test run answers it
    /// itself, so none reaches the screen.
    var ask: @MainActor (SetupDialog) async -> SetupDialog.Button = { await $0.run() }
    /// What `agent-hooks.sh` runs with. A test run gives it only a home folder of its own, so the
    /// user's hook files cannot be found.
    var hooksEnvironment = ProcessInfo.processInfo.environment
    /// A test run has a stand-in, so it never registers Notched.
    var loginItems: any LoginItems = SystemLoginItems()
    /// Whether the user has yet to see the tour. A test run keeps its own note of it.
    var isNew = !UserDefaults.standard.bool(forKey: "welcomed")
    var welcomed: @MainActor () -> Void = { UserDefaults.standard.set(true, forKey: "welcomed") }
}

/// The shell. Holds the one `NotchState`, turns every input into a `NotchEvent`, and after each
/// change matches the AppKit world to the state's projections. It makes no decisions: an `if`
/// about timer or opening behaviour belongs in `NotchState.reduce`, not here.
///
/// Inputs → `send`:
///   global + local mouse monitors          → .pointerMoved / .pointerDown
///   didChangeScreenParameters              → .screensChanged
///   NSWorkspace.didWake, DeadlineAlarm     → .tick
///   AgentInbox (files, T3 Code, agent exits, wake) → .agents
///   AdapterSource (the adapter's stream)   → .nowPlaying
///   SystemVolume (CoreAudio listeners)     → .outputVolume
///   SystemSampler (kernel, IOKit, disk)    → .system
///   AppUsageSampler (ps, top, nettop, …)   → .usage
///   views                                  → everything else
///
/// Outputs ← `reconcile` (each one does nothing when AppKit already matches):
///   geometry.canvas  → panel frame
///   capturesPointer  → panel.ignoresMouseEvents
///   nextDeadline     → alarm
///   statusPace       → SystemSampler
///   usageRequest     → AppUsageSampler
///   agents.focusRequest → Focuser
///   media.request    → MediaSink
///   saving.request   → YtRustLink (yt-rust's control socket)
///   welcome.request  → SetupMenu (the hooks script)
///   welcome ending   → ShellOptions.welcomed
///   layout           → SwiftUI, which observes `state` directly
@MainActor
@Observable
final class NotchController {
    /// The only stored copy. Views read it; only `send` writes it.
    private(set) var state: NotchState

    private(set) var showsT3Threads: Bool
    @ObservationIgnored private var askingForT3Access = false
    @ObservationIgnored let options: ShellOptions
    @ObservationIgnored private(set) var panel: NotchPanel?
    @ObservationIgnored private let alarm = DeadlineAlarm()
    @ObservationIgnored let focuser: Focuser
    @ObservationIgnored private(set) var inbox: AgentInbox?
    @ObservationIgnored private(set) var replyServer: AgentReplyServer?
    @ObservationIgnored let artwork = ArtworkCache()
    @ObservationIgnored let setup: SetupMenu
    @ObservationIgnored private(set) var media: MediaSink?
    @ObservationIgnored private(set) var link: YtRustLink?
    @ObservationIgnored private var mediaSource: AdapterSource?
    @ObservationIgnored private var sampler: SystemSampler?
    @ObservationIgnored private var usageSampler: AppUsageSampler?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    init(geometry: NotchGeometry, options: ShellOptions = ShellOptions()) {
        state = NotchState(geometry: geometry, now: .now)
        self.options = options
        showsT3Threads = options.t3Enabled
        focuser = Focuser(mayActivate: options.mayActivateApps)
        setup = SetupMenu(options: options)
    }

    /// Creates and shows the panel, installs monitors and observers, and reconciles once.
    func start() {
        guard panel == nil else { return }
        let panel = NotchPanel(
            frame: state.geometry.canvas,
            content: NotchView(controller: self),
            willOpenMenu: { [setup] in setup.willOpen() }
        )
        self.panel = panel
        panel.orderFrontRegardless()
        if options.followsRealInput {
            installMonitors()
            installObservers()
        }
        let source = options.followsRealMedia
            ? AdapterSource(bundle: .main, artwork: artwork) { [weak self] in self?.send(.nowPlaying($0)) } : nil
        let volume = options.followsRealMedia ? SystemVolume { [weak self] in self?.send(.outputVolume($0)) } : nil
        media = MediaSink(source: source, volume: volume)
        link = YtRustLink(path: options.followsRealMedia ? YtRustSocket.defaultPath : nil) { [weak self] id, reply in
            self?.send(.playlistReply(id, reply))
        }
        let replyServer = AgentReplyServer(path: options.agentReplySocket) { [weak self] id, error in
            self?.send(.agentReplyResult(id, error: error))
        }
        self.replyServer = replyServer
        replyServer.start()
        mediaSource = source
        if options.followsRealSystem {
            sampler = SystemSampler { [weak self] in self?.send(.system($0)) }
            usageSampler = AppUsageSampler { [weak self] in self?.send(.usage($0)) }
        }
        reconcile(from: nil)
        let inbox = AgentInbox(directory: options.agentInbox, t3: showsT3Threads ? options.t3 : nil) { [weak self] in self?.send(.agents($0)) }
        self.inbox = inbox
        inbox.start()
        source?.start()
        volume?.start()
        if options.isNew { showWelcome() }
    }

    /// Hook setup never grants access to another app's database.
    func setT3Access(_ enabled: Bool) async {
        guard showsT3Threads != enabled, !askingForT3Access else { return }
        if enabled {
            askingForT3Access = true
            let answer = await options.ask(.t3Access)
            askingForT3Access = false
            guard answer == .allow else { return }
        }
        showsT3Threads = enabled
        options.saveT3Access(enabled)
        inbox?.setT3Store(enabled ? options.t3 : nil)
    }

    /// Opens the notch on the tour, once it is known which agents are here.
    func showWelcome() {
        Task {
            let found = await setup.look()
            setup.willOpen()
            send(.welcome(.begin(found, staysHere: setup.login != .unavailable)))
        }
    }

    /// Ends the adapter process, which would otherwise outlive the app until its next write.
    func stop() {
        replyServer?.stop()
        usageSampler?.stop()
        mediaSource?.stop()
        sampler?.stop()
    }

    /// The single entry point for change. Reads the clock once per event, and assigns only on a
    /// change, so 120 Hz mouse moves that do not cross the shape's edge never touch SwiftUI.
    func send(_ event: NotchEvent) { send(event, at: .now) }

    /// Only a test passes its own `now`, to play minutes of readings in a moment.
    func send(_ event: NotchEvent, at now: Instant) {
        var next = state
        next.reduce(event, at: now)
        guard next != state else { return }
        let old = state
        state = next
        reconcile(from: old)
    }

    private func reconcile(from old: NotchState?) {
        guard let panel else { return }
        if panel.frame != state.geometry.canvas {
            panel.setFrame(state.geometry.canvas, display: true)
        }
        if panel.ignoresMouseEvents == state.capturesPointer {
            panel.ignoresMouseEvents = !state.capturesPointer
        }
        if options.mayTakeKeyboard, panel.allowsKeyInput != state.acceptsKeyInput {
            panel.allowsKeyInput = state.acceptsKeyInput
            if state.acceptsKeyInput {
                panel.makeKey()
            } else if panel.isKeyWindow {
                panel.orderOut(nil)
                panel.orderFrontRegardless()
            }
        }
        alarm.arm(at: state.nextDeadline) { [weak self] in self?.send(.tick) }
        sampler?.reflect(state.statusPace)
        usageSampler?.reflect(state.usageRequest)
        focuser.reflect(state.agents.focusRequest)
        replyServer?.reflect(state.agents.replyRequest)
        media?.reflect(state.media.request)
        link?.reflect(state.saving.request)
        setup.reflect(state.welcome?.request) { [weak self] in self?.send(.welcome(.hooksAdded($0))) }
        if old?.welcome != nil, state.welcome == nil { options.welcomed() }

        // The shape changed under a cursor that may not have moved: a deadline can shrink it out
        // from under the pointer. Re-sample, or the canvas keeps taking clicks until the next move.
        if options.followsRealInput, let old, old.activeRect != state.activeRect {
            send(.pointerMoved(NSEvent.mouseLocation, dragging: NSEvent.pressedMouseButtons != 0))
        }
    }

    private func installMonitors() {
        // Global monitors see events routed to other apps (our panel ignoring the mouse, or the
        // pointer elsewhere); local monitors see events routed to us. Both report
        // `NSEvent.mouseLocation`, so the domain sees one stream. No Accessibility permission needed.
        let drags: NSEvent.EventTypeMask = [.leftMouseDragged, .rightMouseDragged]
        // a button let go outside the shape ends the drag that held it open, with no move after it
        let moves: NSEvent.EventTypeMask = drags.union([.mouseMoved, .leftMouseUp, .rightMouseUp])
        let downs: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let handle: @MainActor (NSEvent) -> Void = { [weak self] event in
            let location = NSEvent.mouseLocation
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                self?.send(.pointerDown(location))
            } else {
                self?.send(.pointerMoved(location, dragging: drags.contains(.init(type: event.type))))
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: moves.union(downs), handler: { event in
            MainActor.assumeIsolated { handle(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: moves.union(downs), handler: { event in
            MainActor.assumeIsolated { handle(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func installObservers() {
        let app = NotificationCenter.default
        observers.append((app, app.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let geometry = NotchGeometry.current() { self?.send(.screensChanged(geometry)) }
            }
        }))
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.send(.tick)
                self?.inbox?.scan()
            }
        }))
    }
}

/// Keeps at most one pending wake-up. Re-arming at the same instant does nothing; a new instant
/// replaces the old one. An early or redundant fire costs one `.tick`, which the reducer absorbs.
@MainActor
final class DeadlineAlarm {
    private var armed: (at: Instant, task: Task<Void, Never>)?

    func arm(at instant: Instant?, fire: @escaping @MainActor () -> Void) {
        guard instant != armed?.at else { return }
        armed?.task.cancel()
        armed = nil
        guard let instant else { return }
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(until: instant, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.armed = nil
            fire()
        }
        armed = (instant, task)
    }
}

extension NotchGeometry {
    /// Reads NSScreen into the domain value. Prefers the built-in notched display even when it is
    /// not the main screen, and falls back to a pill on the main screen. Nil only with no screens.
    static func current() -> NotchGeometry? {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? screens.first else {
            return nil
        }
        return NotchGeometry(screenFrame: screen.frame, topInset: screen.safeAreaInsets.top,
                             auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
                             auxiliaryTopRight: screen.auxiliaryTopRightArea)
    }
}
