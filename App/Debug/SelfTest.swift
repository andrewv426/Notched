#if DEBUG
import AppKit
import NotchedCore
import SQLite3

/// An in-process smoke test, run with `NOTCHED_SELFTEST=<output dir>` (see `Scripts/selftest.sh`).
///
/// It drives the real controller, panel and SwiftUI views with synthetic pointer, drag and scroll
/// events, waits on the real deadline alarm, renders the panel to PNG files, and writes
/// `result.txt`: one line per check and a final `RESULT pass=N fail=N skip=N`. The process exits
/// non-zero on any failure.
@MainActor
enum SelfTest {
    static func run(controller: NotchController, output: URL) async {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var log: [String] = []
        var passed = 0, failed = 0, skipped = 0

        func check(_ condition: Bool, _ what: String) {
            log.append((condition ? "ok   " : "FAIL ") + what)
            if condition { passed += 1 } else { failed += 1 }
        }
        func skip(_ what: String, _ why: String) {
            log.append("skip \(what): \(why)")
            skipped += 1
        }
        /// Waits for a condition instead of guessing a delay, so the test is not timing-sensitive.
        func waitFor(_ seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
            return condition()
        }
        func pause(_ seconds: Double) async {
            // a transparent panel off-screen may not commit a change by itself. drawing it starts the animations
            if let view = controller.panel?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            try? await Task.sleep(for: .seconds(seconds))
        }
        /// What the closed notch costs while something moves in it. Only in the foreground: a background
        /// run's panel is transparent and off-screen, so its cost is not the real one.
        func measureCPU(_ what: String) async {
            guard !TestHost.isBackground else { return }
            func used() -> Double {
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
            }
            let start = Date(), before = used()
            try? await Task.sleep(for: .seconds(4))
            log.append(String(format: "PERF closed notch, %@: %.1f%% CPU", what, (used() - before) / Date().timeIntervalSince(start) * 100))
        }
        func render() -> Pixels? {
            guard let view = controller.panel?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep.cgImage.flatMap(Pixels.init)
        }
        /// How many different pictures the panel shows over most of a second. Drawn from the layers as
        /// they are at that moment: `render` leaves out what the window server animates.
        func frames(_ part: (Pixels) -> AnyHashable = { $0.bytes }) async -> Int {
            var seen = Set<AnyHashable>()
            for _ in 0..<5 {
                if let view = controller.panel?.contentView, let layer = view.layer?.presentation(),
                   let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds),
                   let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
                    layer.render(in: context)
                    if let frame = rep.cgImage.flatMap(Pixels.init) { seen.insert(part(frame)) }
                }
                await pause(0.17)
            }
            return seen.count
        }
        func snapshot(_ name: String) -> Pixels? {
            guard let pixels = render() else {
                check(false, "\(name): the snapshot has no bitmap")
                return nil
            }
            do { try pixels.png().write(to: output.appendingPathComponent("\(name).png")) } catch {
                check(false, "\(name): could not write the PNG: \(error.localizedDescription)")
            }
            return pixels
        }
        func dial() -> DialInputView? {
            func find(_ view: NSView) -> DialInputView? {
                view as? DialInputView ?? view.subviews.lazy.compactMap(find).first
            }
            return controller.panel?.contentView.flatMap(find)
        }
        /// A finger held on the tape: move it as far as wanted from where it went down, then lift it.
        func hold(_ view: DialInputView) -> (move: (CGFloat) -> Void, lift: () -> Void) {
            func event(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 0), modifierFlags: [], timestamp: 0,
                                   windowNumber: view.window?.windowNumber ?? 0, context: nil,
                                   eventNumber: 0, clickCount: 1, pressure: 1)
            }
            var x: CGFloat = 300
            func send(_ type: NSEvent.EventType, to handler: (NSEvent) -> Void) {
                if let event = event(type, x: x) { handler(event) } else { check(false, "build a drag event") }
            }
            send(.leftMouseDown, to: view.mouseDown)
            return ({ x = 300 + $0; send(.leftMouseDragged, to: view.mouseDragged) },
                    { send(.leftMouseUp, to: view.mouseUp) })
        }
        func drag(_ view: DialInputView, by points: CGFloat) {
            let finger = hold(view)
            finger.move(points)
            finger.lift()
        }
        func wheel(_ view: DialInputView, lines: Int32) {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: cg) else { return check(false, "build a scroll event") }
            view.scrollWheel(with: event)
        }

        guard let panel = controller.panel else {
            check(false, "the controller created its panel")
            finish(log: log, passed: passed, failed: failed + 1, skipped: skipped, output: output)
        }
        let g = controller.state.geometry
        func share(_ size: CGSize) -> Double { size.width * size.height / (g.canvas.width * g.canvas.height) }
        let expandedShare = share(g.size(for: .expanded))
        let accent: (UInt8, UInt8, UInt8) = (255, 92, 51), ink: (UInt8, UInt8, UInt8) = (247, 247, 247)
        // Where a real cursor rests when pushed up into the notch: the screen's top edge.
        let onNotch = CGPoint(x: g.notch.midX, y: g.screenFrame.maxY)
        let inPanel = CGPoint(x: g.notch.midX, y: g.activeRect(for: .expanded).minY + 20)
        let farAway = CGPoint(x: g.screenFrame.minX + 40, y: g.screenFrame.minY + 40)
        var state: NotchState { controller.state }

        log.append("note screen \(g.screenFrame), notch \(g.notch), hardware notch: \(g.hasHardwareNotch), background: \(TestHost.isBackground)")
        // the two "keeps moving" checks only prove something about Reduce Motion where it is on
        log.append("note Reduce Motion: \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")

        // MARK: The tour of a first launch, on a Mac without agents

        check(await waitFor { state.welcome != nil } && state.welcome?.step == .hello && state.layout == .expanded,
              "a first launch opens the notch on the tour")
        controller.send(.pointerMoved(farAway, dragging: false))
        controller.send(.pointerDown(farAway))
        await pause(1)
        check(state.welcome?.step == .hello && panel.ignoresMouseEvents,
              "it stays open with the pointer away, and lets clicks elsewhere through")
        if let pixels = snapshot("00-tour-hello") {
            check(pixels.share(of: accent) > 0 && pixels.opaqueShare > expandedShare * 0.8, "the tour's first step is drawn")
        }
        controller.send(.welcome(.next))
        await pause(1)
        check(state.welcome?.step == .focus && dial() != nil, "its second step has a dial to drag")
        _ = snapshot("00-tour-focus")
        controller.send(.welcome(.next))
        await pause(1)
        check(state.welcome?.step == .music, "then music")
        _ = snapshot("00-tour-music")
        controller.send(.welcome(.next))
        await pause(1)
        check(state.welcome?.step == .ready, "with no agent on this Mac it does not offer to connect one")
        check(TestHost.toursFinished == 0, "and until the end it counts as not seen")
        controller.send(.welcome(.next))
        check(state.layout == .dormant && TestHost.toursFinished == 1, "Done closes the notch, and the tour counts as seen")

        // MARK: Launch

        check(state.layout == .dormant, "launches closed and idle")
        check(panel.frame == g.canvas, "the panel's frame is the canvas \(g.canvas), got \(panel.frame)")
        check(panel.frame.maxY == g.screenFrame.maxY && state.activeRect == g.notch,
              "the panel hangs from the top edge and the idle shape matches the notch")
        check(panel.isVisible && panel.level == .statusBar, "the panel is on screen above the menu bar")
        check(panel.styleMask.contains(.nonactivatingPanel) && !panel.isKeyWindow, "the panel is non-activating and not key")
        check(panel.ignoresMouseEvents, "closed with the pointer away, the panel lets clicks through")
        check(!NSApp.isActive, "launching does not make the app active")
        await pause(0.3)
        if let pixels = snapshot("01-dormant") {
            let black = pixels.share(of: (0, 0, 0))
            let expected = (g.notch.width * g.notch.height) / (g.canvas.width * g.canvas.height)
            check(abs(black - expected) < 0.03, "only the notch is drawn: black covers \(percent(black)) of the canvas (expected about \(percent(expected)))")
        }

        // MARK: Opening

        controller.send(.pointerMoved(onNotch, dragging: false))
        check(!panel.ignoresMouseEvents, "with the pointer on the notch, the panel takes the mouse")
        await pause(0.4)
        check(state.layout == .dormant, "resting the pointer on the notch does not open it")
        controller.send(.pointerDown(onNotch))
        check(state.layout == .expanded, "a click opens the notch at once")
        check(!panel.isKeyWindow, "opening does not make the panel key")
        await pause(0.8)
        if let pixels = snapshot("02-expanded-idle") {
            check(pixels.opaqueShare > expandedShare * 0.8, "the open panel is drawn")
        }

        controller.send(.pointerMoved(farAway, dragging: false))
        check(panel.ignoresMouseEvents, "with the pointer away, clicks go through at once")
        check(await waitFor { state.layout == .dormant }, "leaving closes the notch after the grace period (the deadline alarm fired)")

        controller.send(.pointerMoved(onNotch, dragging: true))
        check(panel.ignoresMouseEvents, "dragging across the closed notch does not take the mouse")
        controller.send(.pointerMoved(farAway, dragging: false))

        // MARK: The dial: drag and scroll to a length, then start it

        controller.send(.pointerDown(onNotch))
        await pause(0.8)
        if let view = dial() {
            drag(view, by: -5 * DurationDial.pitch)
            check(state.startable.seconds == 55 * 60, "dragging the tape left by five minutes adds five, got \(state.startable.seconds / 60)")
            await pause(0.3)
            drag(view, by: 2000)
            check(state.startable.seconds == 60, "the dial stops at one minute")
            await pause(0.3)
            wheel(view, lines: -1)
            check(state.startable.seconds == 2 * 60, "a wheel click is a minute, got \(state.startable.seconds / 60)")

            // 4.9 points is past halfway to the next minute on a plain tape, and short of it on a detent
            controller.send(.setLength(minutes: 25))
            await pause(0.6)
            drag(view, by: -0.7 * DurationDial.pitch)
            check(state.startable.seconds == 25 * 60, "a five holds against a short drag, got \(state.startable.seconds / 60)")
            await pause(0.3)
            controller.send(.setLength(minutes: 20))
            await pause(0.6)
            var passed: [Int] = []
            let finger = hold(view)
            for points in 1...80 {
                finger.move(-CGFloat(points))
                await pause(0.02)
                let under = state.startable.seconds / 60
                if passed.last != under { passed.append(under) }
                if points == 30 { _ = snapshot("03b-tape-between-fives") }
            }
            finger.lift()
            check(passed == Array(20...passed[passed.count - 1]) && passed.count > 10,
                  "a slow drag passes every minute, fives included, got \(passed)")
        } else {
            check(false, "the open timer page has a dial")
        }
        controller.send(.setLength(minutes: 15))
        check(!panel.isKeyWindow, "setting a length never makes the panel key")
        await pause(0.6)
        _ = snapshot("03-dialled")
        controller.send(.timer(.start))
        guard case .running(let run) = state.countdown else {
            check(false, "Start runs the dialled length, got \(state.countdown)")
            finish(log: log, passed: passed, failed: failed, skipped: skipped, output: output)
        }
        check(run.total.seconds == 15 * 60 && run.phase == .focus, "Start runs 15 minutes of focus")

        controller.send(.timer(.pause))
        let left = state.countdown.remaining(at: .now)
        await pause(0.3)
        check(state.countdown.remaining(at: .now) == left, "a paused timer holds its remainder")
        controller.send(.timer(.resume))
        check(state.countdown.deadline != nil, "resume runs again")
        await pause(0.6)
        _ = snapshot("04-running-open")

        controller.send(.pointerMoved(inPanel, dragging: false))
        controller.send(.pointerMoved(farAway, dragging: false))
        check(await waitFor { state.layout == .glance }, "closed while running, the notch shows the glance wings")
        await pause(0.8)
        if let pixels = snapshot("05-glance") {
            let black = pixels.share(of: (0, 0, 0))
            let size = g.size(for: .glance)
            let expected = (size.width * size.height) / (g.canvas.width * g.canvas.height)
            check(black > expected * 0.6 && black < expected * 1.1,
                  "the wings are drawn: black covers \(percent(black)) of the canvas (shape is \(percent(expected)))")
            check(pixels.share(of: (255, 255, 255), tolerance: 60) > 0.0005, "the wings show white text")
        }
        await measureCPU("a timer running")
        controller.send(.timer(.reset))
        check(state.layout == .dormant, "reset returns to idle and closed")
        controller.send(.pointerDown(onNotch))
        controller.send(.setLength(minutes: 50))
        controller.send(.pointerDown(farAway))
        await measureCPU("idle")

        // MARK: Completion and the next phase

        guard let two = TimerDuration(seconds: 2) else { return }
        controller.send(.pointerDown(onNotch))
        controller.send(.run(two, .focus))
        controller.send(.pointerDown(farAway))
        check(state.layout == .glance, "a run starts at once, and a click outside closes the notch")
        check(await waitFor(4) { state.layout == .alert }, "at the deadline the notch pulses Done (the alarm fired)")
        check(state.selection == .rest, "after a focus, the break is selected")
        await pause(0.8)
        _ = snapshot("06-alert")
        controller.send(.pointerDown(onNotch))
        check(state.layout == .expanded && state.ringing == nil, "clicking opens the finished timer and stops the pulse")
        check(state.startable.seconds == 10 * 60, "Start would run the 10-minute break")
        await pause(0.8)
        _ = snapshot("07-done-open")
        controller.send(.pointerDown(farAway))
        check(state.layout == .dormant, "once seen, a finished timer closes to the bare notch")

        controller.send(.pointerDown(onNotch))
        controller.send(.run(two, .rest))
        check(await waitFor(4) { state.ringing != nil }, "a timer that finishes while the notch is open still pulses")
        check(state.selection == .focus, "after the break, focus is selected")
        controller.send(.timer(.reset))
        controller.send(.pointerDown(farAway))
        controller.send(.pointerMoved(farAway, dragging: false))

        // MARK: Agents

        guard let inbox = controller.inbox, let me = AgentProcess.info(getpid()) else {
            check(false, "the controller watches an agent inbox")
            finish(log: log, passed: passed, failed: failed, skipped: skipped, output: output)
        }
        check(inbox.directory.path.hasPrefix(output.path), "the self-test reads its own agent inbox, not the user's")
        check(state.agents.visible.isEmpty, "the test inbox starts empty")
        func record(_ session: String, _ status: AgentStatus, project: String, tool: String? = "Bash",
                    agent: AgentTool = .claude, host: String = "com.apple.Terminal", process: AgentProcess.Info? = me,
                    promptPreview: String? = nil, detail: String? = nil, branch: String? = nil,
                    replyToken: String? = nil, brief: String? = nil, questions: [AgentQuestion]? = nil) {
            let now = Date().timeIntervalSince1970
            let cwd = output.appendingPathComponent("projects/\(project)", isDirectory: true)
            var r = AgentRecord(tool: agent, session: session, cwd: cwd.path, status: status,
                                toolName: tool, since: now, updated: now, ended: false, pid: process?.pid,
                                pidStart: process?.start, host: host, promptPreview: promptPreview, toolDetail: detail,
                                replyToken: replyToken, brief: brief, questions: questions)
            r.branch = branch
            guard let name = AgentRecord.fileName(tool: agent, session: session),
                  let data = try? JSONEncoder().encode(r) else { return check(false, "encode \(session)") }
            do { try data.write(to: inbox.directory.appendingPathComponent(name), options: .atomic) } catch {
                check(false, "write \(session): \(error.localizedDescription)")
            }
        }
        func visible(_ session: String) -> AgentSession? { state.agents.visible.first { $0.id.session == session } }

        record("busy-2", .working, project: "Notched", tool: "apply_patch", agent: .codex, host: "com.t3tools.t3code",
               detail: "Editing NotchView.swift", branch: "agent-status")
        check(await waitFor { state.layout == .peek && state.wings == [.agentsBusy(count: 1)] },
              "one working agent shows the activity counts")
        await pause(0.8)
        if let pixels = snapshot("08-agents-busy") {
            let size = g.size(for: .peek)
            let expected = (size.width * size.height) / (g.canvas.width * g.canvas.height)
            let black = pixels.share(of: (0, 0, 0))
            check(black > expected * 0.6 && black < expected * 1.1,
                  "the busy wings are drawn: black covers \(percent(black)) of the canvas (shape is \(percent(expected)))")
            check(pixels.share(of: ink, tolerance: 40) > 0.0001 && pixels.share(of: accent, tolerance: 40) == 0,
                  "the busy wings are neutral: nothing needs the user")
        }
        check(await frames() > 1, "the working dial keeps turning")
        await measureCPU("an agent working")

        record("busy-1", .working, project: "flotion", detail: "Running the build")
        record("ask", .permission, project: "checkout-api", detail: "npm run test:webhooks", branch: "stripe-retries")
        check(await waitFor { state.layout == .callout }, "an agent that needs permission takes the wings")
        if case .agentAttention(let top, let others) = state.wings.first {
            check(top.id.session == "ask" && others == 0 && state.agents.toReview.count == 1,
                  "the review count includes the waiting session")
        } else {
            check(false, "the wings show agent attention, got \(String(describing: state.wings))")
        }
        await pause(0.8)
        if let pixels = snapshot("09-agent-attention") {
            check(pixels.share(of: accent, tolerance: 40) > 0.0002, "the callout is in the accent")
        }

        // only the accent, since the dial beside it turns. the ring rests for most of a second between knocks
        var knocks = false
        for _ in 0..<3 where !knocks { knocks = await frames { $0.share(of: accent, tolerance: 60) } > 1 }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        check(knocks != still, still ? "under Reduce Motion no ring moves" : "a ring keeps going out while an agent waits")
        await measureCPU("an agent waiting")
        controller.send(.pointerDown(onNotch))
        check(state.layout == .expanded && state.page == .agents, "clicking the calling notch opens the Agents page")
        check(state.agents.attention.map(\.id.session) == ["ask"], "opening the Agents page clears nothing")
        check(visible("busy-2")?.id.tool == .codex, "a Codex session is listed beside Claude Code's")
        check(visible("busy-2")?.branch == "agent-status" && visible("ask")?.toolDetail == "npm run test:webhooks",
              "agent rows carry the repository branch and current action")
        check(state.agents.visible.map(\.id.session) == ["ask", "busy-1", "busy-2"] ||
              state.agents.visible.map(\.id.session) == ["ask", "busy-2", "busy-1"],
              "the list puts needs-input first, got \(state.agents.visible.map(\.id.session))")
        await pause(0.8)
        if let pixels = snapshot("10-agents-page") {
            check(pixels.opaqueShare > share(state.activeRect.size) * 0.8, "the grouped Agents page is drawn")
            check(pixels.share(of: accent, tolerance: 40) > 0.0003, "the needs-input row carries the accent")
        }
        controller.send(.showPage(.timer))
        check(state.page == .timer, "the Timer chip goes back to the timer")
        controller.send(.showPage(.agents))
        controller.send(.pointerDown(farAway))
        check(state.layout == .callout && state.agents.attention.first?.id.session == "ask",
              "closing the notch leaves the needs-input callout up")
        controller.send(.pointerDown(onNotch))
        controller.send(.agentDismissed(AgentSessionID(tool: .claude, session: "ask")))
        check(state.surface.isOpen && visible("ask") != nil, "dismissing needs-input keeps its row and the notch open")
        controller.send(.pointerDown(farAway))
        check(state.layout == .peek && state.agents.tone == .permission,
              "once dismissed, needs-input gives the wings back to the busy agents, tinted")

        // Subagents, written the way the helper writes them, under busy-1.
        func subagent(_ session: String, _ status: AgentStatus, name: String, detail: String? = nil) {
            let now = Date().timeIntervalSince1970
            let r = AgentRecord(tool: .claude, session: session, cwd: output.path, status: status, toolName: "Bash",
                                since: now, updated: now, ended: false, pid: me.pid, pidStart: me.start,
                                host: "com.apple.Terminal", toolDetail: detail, parent: "busy-1", name: name)
            do {
                try JSONEncoder().encode(r).write(to: inbox.directory.appendingPathComponent("claude-\(session).json"),
                                                  options: .atomic)
            } catch { check(false, "write \(session): \(error.localizedDescription)") }
        }
        func parentEntry() -> AgentEntry? {
            state.agents.groups.flatMap(\.entries).first { $0.id.session == "busy-1" }
        }
        subagent("sub-tests", .working, name: "Run the tests", detail: "swift test")
        subagent("sub-search", .done, name: "Explore")
        check(await waitFor { parentEntry()?.subagents.count == 2 }, "subagents fold under their session")
        check(state.agents.visible.count == 3 && parentEntry()?.shown.isEmpty == true,
              "they are not sessions of their own, and start folded away")
        controller.send(.pointerDown(onNotch))
        let foldedHeight = state.activeRect.height
        await pause(0.8)
        _ = snapshot("10b-subagents-folded")
        controller.send(.agentSubagentsToggled(AgentSessionID(tool: .claude, session: "busy-1")))
        check(state.surface.isOpen && parentEntry()?.shown.count == 2 && state.activeRect.height > foldedHeight,
              "the disclosure unfolds them and the panel grows, with the notch still open")
        await pause(0.8)
        _ = snapshot("10c-subagents-unfolded")
        controller.send(.agentSubagentsToggled(AgentSessionID(tool: .claude, session: "busy-1")))
        subagent("sub-tests", .permission, name: "Run the tests", detail: "rm -rf .build")
        check(await waitFor { parentEntry()?.shown.map(\.id.session) == ["sub-tests"] },
              "a subagent that asks shows while folded")
        check(state.agents.attention.map(\.id.session) == ["sub-tests"], "and it takes the attention")
        await pause(0.8)
        if let pixels = snapshot("10d-subagent-asking") {
            check(pixels.share(of: accent, tolerance: 40) > 0.0003, "the asking subagent carries the accent")
        }
        controller.send(.pointerDown(farAway))
        for name in ["sub-tests", "sub-search"] {
            try? FileManager.default.removeItem(at: inbox.directory.appendingPathComponent("claude-\(name).json"))
        }
        check(await waitFor { parentEntry()?.subagents.isEmpty == true }, "subagents whose files are gone leave")

        let retries = [
            AgentQuestion(text: "How should failed Stripe webhooks be retried before the event counts as lost?", choices: [
                .init(label: "Exponential backoff", detail: "Five attempts over an hour, then the dead-letter queue"),
                .init(label: "Fixed interval", detail: "Every five minutes for a day"),
                .init(label: "Let Stripe retry", detail: "Return a 500 and keep no state of our own"),
            ]),
            AgentQuestion(text: "Who should hear about an event that is lost?"),
        ]
        record("ask-perm", .permission, project: "Notched", tool: "Bash", detail: "git push --force-with-lease",
               branch: "feat/auth", replyToken: "tok-perm", brief: "Publish the rebased branch")
        record("ask-plan", .question, project: "Notched", tool: "ExitPlanMode", branch: "main", replyToken: "tok-plan",
               brief: "Move replies to a local socket: Open agent-reply.sock with mode 0600 and answer each hook on it")
        record("ask-question", .question, project: "checkout-api", tool: "AskUserQuestion", agent: .claude,
               branch: "stripe-retries", replyToken: "tok-question", brief: retries[0].text, questions: retries)
        record("told-done", .done, project: "flotion", tool: nil, branch: "sync",
               brief: "Fixed the sync loop: two windows no longer write the same page, and a test covers it.")
        check(await waitFor {
            visible("ask-perm")?.prompt == .permission && visible("ask-plan")?.prompt == .plan
                && visible("ask-question")?.prompt == .question
        }, "each replyable session offers the answers to what it asks")
        controller.send(.pointerDown(onNotch))
        await pause(0.8)
        _ = snapshot("10e-agent-reply-actions")
        let planID = AgentSessionID(tool: .claude, session: "ask-plan")
        controller.send(.agentReplyBegin(planID))
        await pause(0.8)
        _ = snapshot("10f-agent-reply-empty")
        controller.send(.agentReplyTextChanged("Keep the socket fail-open when Notched is closed"))
        check(state.acceptsKeyInput && panel.allowsKeyInput == !TestHost.isBackground && !(TestHost.isBackground && panel.isKeyWindow),
              "composing a reply takes the keyboard, but never from the user in a background run")
        await pause(0.8)
        _ = snapshot("10g-agent-reply-typed")
        controller.send(.agentReplySend(planID, .deny("Keep the socket fail-open when Notched is closed")))
        if let req = state.agents.replyRequest {
            controller.send(.agentReplyResult(req.id, error: "The prompt has closed"))
            await pause(0.8)
            _ = snapshot("10h-agent-reply-error")
            controller.send(.agentReplySend(planID, .deny("Keep the socket fail-open when Notched is closed")))
        }
        if let req = state.agents.replyRequest {
            controller.send(.agentReplyResult(req.id, error: nil))
        }
        check(!state.acceptsKeyInput && !panel.allowsKeyInput, "sending a reply releases key input")
        let questionID = AgentSessionID(tool: .claude, session: "ask-question")
        controller.send(.agentReplyBegin(questionID))
        await pause(1)
        _ = snapshot("10j-agent-question")
        controller.send(.agentReplySubmit("Exponential backoff"))
        await pause(1)
        _ = snapshot("10k-agent-second-question")
        check(state.agents.composer?.answers == ["Exponential backoff"] && state.acceptsKeyInput, "a choice leads to the next question")
        controller.send(.agentReplySubmit("The on-call channel"))
        check(state.agents.replyRequest?.decision == .answer(["Exponential backoff", "The on-call channel"]),
              "the last answer sends them all")
        if let req = state.agents.replyRequest {
            controller.send(.agentReplyResult(req.id, error: nil))
        }
        let permID = AgentSessionID(tool: .claude, session: "ask-perm")
        controller.send(.agentReplySend(permID, .allow))
        if let req = state.agents.replyRequest {
            controller.send(.agentReplyResult(req.id, error: nil))
        }
        check(state.agents.attention.allSatisfy { $0.id != permID && $0.id != planID }, "answered prompts stop asking")
        await pause(1)
        _ = snapshot("10i-agent-answered")
        controller.send(.pointerDown(farAway))
        for name in ["ask-perm", "ask-plan", "ask-question"] {
            try? FileManager.default.removeItem(at: inbox.directory.appendingPathComponent("claude-\(name).json"))
        }
        check(await waitFor { visible("ask-plan") == nil && visible("ask-perm") == nil && visible("ask-question") == nil }, "answered sessions leave")
        controller.send(.pointerDown(onNotch))
        await pause(0.8)
        _ = snapshot("10l-agent-finished")
        controller.send(.pointerDown(farAway))
        for name in ["told-done"] {
            try? FileManager.default.removeItem(at: inbox.directory.appendingPathComponent("claude-\(name).json"))
        }
        check(await waitFor { visible("told-done") == nil }, "reply test sessions leave")

        record("busy-1", .done, project: "flotion", tool: nil)
        check(await waitFor { state.layout == .callout && state.agents.attention.first?.id.session == "busy-1" },
              "a finished turn takes the wings until it is cleared")
        controller.send(.pointerDown(onNotch))
        controller.send(.pointerDown(farAway))
        check(state.layout == .callout && visible("busy-1") != nil, "opening and closing the notch keeps a finished turn")
        controller.send(.pointerDown(onNotch))
        controller.send(.agentActivated(AgentSessionID(tool: .claude, session: "busy-1")))
        check(!state.surface.isOpen, "clicking a row closes the notch")
        check(controller.focuser.lastRequest?.session.session == "busy-1"
              && controller.focuser.lastRequest?.host == "com.apple.Terminal",
              "clicking a row asks once for the agent's app (a test run activates nothing)")
        check(visible("busy-1") == nil, "a clicked finished turn leaves")

        guard let minute = TimerDuration(seconds: 60) else { return }
        controller.send(.run(minute, .focus))
        check(state.layout == .combined && state.wings == [.timer, .agentsBusy(count: 2)],
              "the timer shares the wings with the agents")
        await pause(0.8)
        if let pixels = snapshot("11-timer-with-agents") {
            check(pixels.share(of: ink, tolerance: 40) > 0.0005, "the agent counts are drawn beside the timer")
        }
        record("busy-2", .question, project: "arcx", tool: nil, agent: .codex, host: "com.t3tools.t3code")
        check(await waitFor { state.layout == .combined && state.agents.attention.first?.status == .question },
              "a new question appears alongside the running timer")
        controller.send(.timer(.reset))

        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        if (try? sleeper.run()) != nil, let process = AgentProcess.info(sleeper.processIdentifier) {
            record("doomed", .working, project: "doomed", process: process)
            check(await waitFor { visible("doomed") != nil }, "an agent with a running process is listed")
            sleeper.terminate()
            check(await waitFor { visible("doomed") == nil }, "an agent whose process exits leaves at once")
            check(!FileManager.default.fileExists(atPath: inbox.directory.appendingPathComponent("claude-doomed.json").path),
                  "and its file is collected")
        } else {
            check(false, "start /bin/sleep as a stand-in agent")
        }

        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/notched-agent")
        // syncHelper refreshes an already-installed helper without creating one from scratch.
        let syncRoot = output.appendingPathComponent("sync-helper", isDirectory: true)
        let syncInbox = syncRoot.appendingPathComponent("agents", isDirectory: true)
        let syncBin = syncRoot.appendingPathComponent("bin", isDirectory: true)
        let syncInstalled = syncBin.appendingPathComponent("notched-agent")
        AgentInbox.syncHelper(in: syncInbox, bundled: helper)
        check(!FileManager.default.fileExists(atPath: syncInstalled.path),
              "helper sync does not install a helper when hooks were never set up")
        try? FileManager.default.createDirectory(at: syncBin, withIntermediateDirectories: true)
        try? Data("stale".utf8).write(to: syncInstalled)
        AgentInbox.syncHelper(in: syncInbox, bundled: helper)
        check((try? Data(contentsOf: syncInstalled)) == (try? Data(contentsOf: helper))
              && FileManager.default.isExecutableFile(atPath: syncInstalled.path),
              "helper sync replaces a stale installed helper with the app's copy")
        func hook(_ json: String, _ agent: AgentTool = .claude, event: String? = nil,
                  in folder: URL? = nil) -> (status: Int32, stdout: Data, seconds: Double)? {
            let p = Process()
            p.executableURL = helper
            p.arguments = ["hook", agent.rawValue] + (event.map { [$0] } ?? [])
            p.environment = [
                AgentInboxPath.environmentKey: (folder ?? inbox.directory).path,
                AgentReplySocket.environmentKey: output.appendingPathComponent("no-reply.sock").path,
            ]
            let input = Pipe(), out = Pipe()
            p.standardInput = input
            p.standardOutput = out
            let started = Date()
            guard (try? p.run()) != nil else { return nil }
            input.fileHandleForWriting.write(Data(json.utf8))
            try? input.fileHandleForWriting.close()
            p.waitUntilExit()
            return (p.terminationStatus, out.fileHandleForReading.readDataToEndOfFile(), Date().timeIntervalSince(started))
        }
        let prompt = hook(#"{"session_id":"helper-e2e","cwd":"/tmp/helper-project","hook_event_name":"UserPromptSubmit"}"#)
        check(prompt?.status == 0 && prompt?.stdout.isEmpty == true, "the built helper exits 0 and prints nothing")
        check(await waitFor { visible("helper-e2e")?.status == .working }, "the helper's prompt event lists the agent as working")
        _ = hook(#"{"session_id":"helper-e2e","hook_event_name":"Stop"}"#)
        check(await waitFor { visible("helper-e2e")?.status == .done && visible("helper-e2e")?.project == "helper-project" },
              "the helper's Stop event shows the turn as done")
        // an inbox no app watches, as when Notched is not running
        let unwatched = output.appendingPathComponent("unwatched-inbox", isDirectory: true)
        func unwatchedFiles() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: unwatched.path)) ?? [] }
        _ = hook(#"{"session_id":"helper-end","hook_event_name":"UserPromptSubmit","prompt":"hi"}"#, in: unwatched)
        check(unwatchedFiles() == ["claude-helper-end.json"], "the helper keeps a record while Notched is not running")
        _ = hook(#"{"session_id":"helper-end","hook_event_name":"SessionEnd"}"#, in: unwatched)
        check(unwatchedFiles().isEmpty, "the helper deletes the record itself when the session ends")
        let junk = hook("not json")
        check(junk?.status == 0 && junk?.stdout.isEmpty == true, "a malformed payload still exits 0 silently")

        let codex = hook(#"{"session_id":"helper-codex","cwd":"/tmp/codex-project","hook_event_name":"PermissionRequest","tool_name":"Bash"}"#, .codex)
        check(codex?.status == 0 && codex?.stdout == Data("{}".utf8), "for Codex the helper replies {} so the hook decides nothing")
        check(await waitFor { visible("helper-codex")?.status == .permission && visible("helper-codex")?.id.tool == .codex },
              "a Codex permission request lists the session as asking")
        _ = hook(#"{"conversation_id":"helper-cursor","hook_event_name":"beforeSubmitPrompt","workspace_roots":["/tmp/cursor-project"]}"#, .cursor)
        _ = hook(#"{"conversation_id":"helper-cursor","hook_event_name":"stop","status":"error","workspace_roots":["/tmp/cursor-project"]}"#, .cursor)
        check(await waitFor { visible("helper-cursor")?.status == .failed && visible("helper-cursor")?.project == "cursor-project" },
              "a Cursor stop with status error shows the turn as failed")
        let agy = hook(#"{"conversationId":"helper-agy","cwd":"/tmp/agy-project","toolCall":{"name":"run_command"}}"#,
                       .antigravity, event: "PostToolUse")
        check(agy?.status == 0 && agy?.stdout == Data("{}".utf8), "for Antigravity the helper replies {}")
        check(await waitFor { visible("helper-agy")?.status == .working && visible("helper-agy")?.toolName == "run_command" },
              "an Antigravity tool call, named on the command line, lists the session as working")
        _ = hook(#"{"session_id":"helper-e2e","hook_event_name":"SubagentStart","agent_id":"helper-sub","agent_type":"Explore"}"#)
        check(await waitFor {
            state.agents.groups.flatMap(\.entries).first { $0.id.session == "helper-e2e" }?.subagents.map(\.name) == ["Explore"]
        }, "the helper's SubagentStart lists a subagent under its session")
        var timings: [Double] = []
        for _ in 0..<30 {
            if let run = hook(#"{"session_id":"helper-perf","hook_event_name":"PostToolUse","tool_name":"Read"}"#) {
                timings.append(run.seconds)
            }
        }
        let median = timings.sorted()[timings.count / 2] * 1000
        log.append(String(format: "PERF helper hook median %.1f ms over %d runs", median, timings.count))
        // About 5 ms on the host and 16 ms in the VM, spawn and pipes included. The guard catches a hook that
        // blocks (on Notched, a lock, the network), not a slow spawn.
        check(timings.count == 30 && median < 50, "a hook costs the agent under 50 ms (median \(Int(median)) ms)")

        func emptyInbox() {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: inbox.directory.path)) ?? [] {
                try? FileManager.default.removeItem(at: inbox.directory.appendingPathComponent(name))
            }
        }
        emptyInbox()
        check(await waitFor { state.agents.visible.isEmpty && state.layout == .dormant }, "an emptied inbox leaves the notch bare")

        // A shell inside a package of a worktree still works on the repository.
        let repository = output.appendingPathComponent("projects/Flotion", isDirectory: true)
        let package = repository.appendingPathComponent(".worktrees/flow-all/Packages/FlotionKit", isDirectory: true)
        do {
            let worktree = repository.appendingPathComponent(".git/worktrees/flow-all", isDirectory: true)
            for folder in [worktree, package] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try "ref: refs/heads/feat/flow-all\n".write(to: worktree.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
            try "gitdir: \(worktree.path)\n".write(to: repository.appendingPathComponent(".worktrees/flow-all/.git"),
                                                  atomically: true, encoding: .utf8)
        } catch { check(false, "write the worktree fixture: \(error.localizedDescription)") }
        let deep = "Flotion/.worktrees/flow-all/Packages/FlotionKit"
        // macOS would ask the user before Notched itself may read a project in Documents
        record("terminal", .working, project: deep, detail: "swift test")
        check(await waitFor { visible("terminal")?.project == "FlotionKit" && visible("terminal")?.branch == nil },
              "the app reads nothing from a project's folder itself")
        let folder = output.appendingPathComponent("projects/\(deep)").path
        _ = hook(#"{"session_id":"terminal","cwd":"\#(folder)","hook_event_name":"UserPromptSubmit"}"#)
        check(await waitFor { visible("terminal")?.project == "Flotion" && visible("terminal")?.branch == "feat/flow-all" },
              "the helper names a session deep in a worktree by its repository and branch")
        emptyInbox()
        check(await waitFor { state.agents.visible.isEmpty }, "the terminal session leaves")

        // A T3 Code chat whose agents have all finished and gone: no hook file is left of any of them.
        let titles = ["Add Venn diagrams and run the final check", "Add timelines to the joined branch", "Timelines: closing round",
                      "Venn diagrams: last round", "Timelines: arrows behind bars, restarted", "Timelines: arrows behind bars"]
        check(writeT3(controller.options.t3, chat: "Project PR review", folder: repository.path, agents: titles),
              "write the T3 Code fixture")
        record("t3-chat", .working, project: deep, host: T3Lineage.host, detail: "swift test --filter FlowTests")
        func chat() -> AgentEntry? { state.agents.groups.flatMap(\.entries).first { $0.id.session == "t3-chat" } }
        check(await waitFor { chat()?.subagents.isEmpty == true } && !controller.showsT3Threads,
              "a hook alone does not enable access to T3 Code threads")
        TestHost.answer = .cancel
        await controller.setT3Access(true)
        check(TestHost.dialogs.last == .t3Access && TestHost.t3Choices.isEmpty && !controller.showsT3Threads,
              "cancel leaves T3 Code access off")
        TestHost.answer = .allow
        await controller.setT3Access(true)
        check(TestHost.t3Choices == [true], "only explicit approval enables T3 Code access")
        check(await waitFor { chat()?.subagents.count == titles.count }, "a T3 Code chat lists the agents it started, also once they are gone")
        check(chat()?.subagents.map(\.name) == titles && state.agents.visible.count == 1, "each by its title, latest first, in one row")
        check(chat()?.session.project == "Flotion", "the chat keeps its project's name wherever its shell is")
        controller.send(.pointerDown(onNotch))
        if let id = chat()?.id { controller.send(.agentSubagentsToggled(id)) }
        await pause(0.8)
        _ = snapshot("11b-t3-chat")
        inbox.scan()
        await controller.setT3Access(false)
        check(chat()?.subagents.isEmpty == true && TestHost.t3Choices == [true, false],
              "turning off access immediately removes thread details but keeps the hook row")
        await pause(0.2)
        check(chat()?.subagents.isEmpty == true, "an earlier read cannot restore titles after disabling access")
        controller.send(.pointerDown(farAway))
        controller.send(.pointerMoved(farAway, dragging: false))
        emptyInbox()
        check(await waitFor { state.agents.visible.isEmpty && state.layout == .dormant }, "a chat that is over leaves with its agents")

        // MARK: Music (synthetic now-playing events; no player is read or controlled)

        guard let media = controller.media else {
            check(false, "the controller has a media sink")
            finish(log: log, passed: passed, failed: failed, skipped: skipped, output: output)
        }
        check(state.media.nowPlaying == nil && state.media.volume == nil && media.count == 0,
              "a test run reads no real player or volume and has sent nothing")
        let artColour: (UInt8, UInt8, UInt8) = (230, 40, 160)
        let art = Pixels.squarePNG(colour: artColour).flatMap(controller.artwork.insert)
        check(art != nil, "artwork bytes go into the cache")
        let music = Player(bundleID: "com.apple.Music", name: "Music")
        func song(_ title: String, length: Double? = 215) -> NowPlaying {
            NowPlaying(player: music, track: Track(title: title, artist: "The Fixtures", album: "Self-Test",
                                                   duration: length.map { .seconds($0) }, artwork: art),
                       playback: .playing(elapsed: .seconds(30), instant: .now, rate: 1))
        }
        controller.send(.outputVolume(OutputVolume(level: 0.6, isMuted: false)))
        let first = song("Synthetic Song")
        controller.send(.nowPlaying(first))
        check(state.layout == .music, "playing music fills the closed notch's wings")
        await pause(0.8)
        if let pixels = snapshot("12-music-wings") {
            let size = g.size(for: .music)
            let expected = (size.width * size.height) / (g.canvas.width * g.canvas.height)
            let black = pixels.share(of: (0, 0, 0))
            check(black > expected * 0.6 && black < expected * 1.1,
                  "the music wings are drawn: black covers \(percent(black)) of the canvas (shape is \(percent(expected)))")
            check(pixels.share(of: artColour, tolerance: 30) > 0.0003, "the wings show the artwork")
        }

        check(await frames() > 1, "the music bars keep dancing")
        await measureCPU("music playing")
        controller.send(.pointerDown(onNotch))
        check(state.layout == .expanded && state.page == .music, "clicking the music wings opens the music page")
        await pause(0.8)
        if let pixels = snapshot("13-music-page") {
            check(pixels.opaqueShare > expandedShare * 0.8, "the music page is drawn")
            check(pixels.share(of: artColour, tolerance: 30) > 0.002, "the page shows the artwork")
            check(pixels.share(of: (255, 255, 255), tolerance: 40) > 0.003, "the page shows the title and the play button")
        }
        controller.send(.media(.togglePlayPause))
        check(media.lastCommand == .pause && media.count == 1 && state.media.nowPlaying?.isPlaying == false,
              "play/pause sends pause once and shows it paused at once")
        controller.send(.nowPlaying(first))
        check(state.media.nowPlaying?.isPlaying == false, "a stale playing report does not undo the click")
        controller.send(.media(.next))
        check(media.lastCommand == .next && media.count == 2, "next is sent once")
        controller.send(.media(.previous))
        check(media.lastCommand == .previous && media.count == 3, "previous is sent once")
        controller.send(.media(.seek(to: .seconds(90))))
        check(media.lastCommand == .seek(to: .seconds(90)), "a click on the scrubber seeks")
        controller.send(.media(.setVolume(0.25)))
        check(media.lastCommand == .setVolume(0.25) && state.media.volume?.level == 0.25, "the slider sets the Mac's volume")
        controller.send(.showPage(.timer))
        check(state.page == .timer && state.pages == [.timer, .music, .status], "the timer page offers a music chip")
        await pause(0.6)
        _ = snapshot("14-timer-page-with-music")
        controller.send(.pointerDown(farAway))

        controller.send(.nowPlaying(song("Second Song")))
        controller.send(.run(minute, .focus))
        record("music-agent", .working, project: "Notched", agent: .codex,
               promptPreview: "Give each activity its own section in the notch")
        record("music-done", .done, project: "marketing-site", agent: .cursor, promptPreview: "Refresh the landing page")
        check(await waitFor {
            state.layout == .combined && state.activityPages == [.timer, .agents] && state.media.isShowing &&
            visible("music-agent")?.status == .working && state.agents.toReview.map(\.status) == [.done]
        }, "the timer and agents have the wings while music keeps playing")
        // before the ring around the mark starts to fade, at 0.9 s
        await pause(0.5)
        if let pixels = snapshot("16-all-activities") {
            check(pixels.share(of: artColour, tolerance: 30) == 0 &&
                  pixels.share(of: ink, tolerance: 40) > 0.0005 &&
                  // the dial's one lit notch is thin enough to blend with the black
                  pixels.share(of: accent, tolerance: 70) > 0,
                  "the shared wings draw agent activity and timer progress with artwork hidden")
        }
        let activityPages: [PanelPage] = [.timer, .agents]
        let sections = g.activitySections(for: activityPages)
        check(sections.map(\.page) == activityPages, "the timer and agent counts occupy opposite wings")
        // beside a cutout the sections leave it free, without one they meet in the middle
        let gap = g.hasHardwareNotch ? (g.notch.minX, g.notch.maxX) : (g.notch.midX, g.notch.midX)
        check(sections.map { $0.rect.width } == [78, 78] &&
              sections.allSatisfy { $0.rect.minY == g.notch.minY && $0.rect.height == g.notch.height } &&
              sections[0].rect.maxX == gap.0 && sections[1].rect.minX == gap.1 && state.activeRect.midX == g.notch.midX,
              "the compact strip extends 78 points either side")
        if let longest = TimerDuration(seconds: TimerDuration.range.upperBound) {
            controller.send(.timer(.reset))
            controller.send(.run(longest, .focus))
            await pause(0.45)
            _ = snapshot("18-compact-long-timer")
        }
        controller.send(.pointerDown(CGPoint(x: sections[1].rect.midX, y: g.notch.minY - 1)))
        check(!state.surface.isOpen, "a click below the inline strip passes through")
        for (page, rect) in sections {
            controller.send(.pointerDown(CGPoint(x: rect.midX, y: rect.midY)))
            check(state.surface.isOpen && state.page == page, "clicking the \(page) section opens its page")
            if page == .timer {
                controller.send(.showPage(.music))
                check(state.page == .music, "music is available in the expanded notch while its artwork is hidden")
            } else if page == .agents {
                await pause(0.45)
                _ = snapshot("17-agents-completed")
                check(visible("music-done") != nil, "opening the Agents page keeps the completed turn")
                controller.send(.agentsFinishedCleared)
                check(visible("music-done") == nil && visible("music-agent") != nil && state.surface.isOpen,
                      "Clear removes the completed turn and leaves the working agent")
            }
            controller.send(.pointerDown(farAway))
        }
        controller.send(.timer(.reset))
        check(state.activityPages == [.agents, .music], "music returns to the wings when only music and agents are active")
        await pause(0.45)
        if let pixels = snapshot("19-music-with-agents") {
            check(pixels.share(of: artColour, tolerance: 30) > 0.0003, "the album artwork returns with two activities")
        }
        try? FileManager.default.removeItem(at: inbox.directory.appendingPathComponent("codex-music-agent.json"))
        check(await waitFor { state.layout == .music }, "music stays visible when the agent leaves")

        controller.send(.nowPlaying(song("Live Radio", length: nil)))
        controller.send(.pointerDown(onNotch))
        let sent = media.count
        controller.send(.media(.seek(to: .seconds(10))))
        check(media.count == sent, "a live stream cannot seek")
        await pause(0.8)
        _ = snapshot("15-music-live")
        controller.send(.pointerDown(farAway))

        // MARK: Saving to a yt-rust playlist

        guard let link = controller.link else {
            check(false, "the controller has a yt-rust link")
            finish(log: log, passed: passed, failed: failed, skipped: skipped, output: output)
        }
        controller.send(.pointerDown(onNotch))
        controller.send(.playlist(.open))
        check(link.count == 0, "Music, not yt-rust, plays: the save picker does not open")
        controller.send(.pointerDown(farAway))

        let ytRust = Player(bundleID: Player.ytRustBundleID, name: "yt-rust")
        controller.send(.nowPlaying(NowPlaying(
            player: ytRust,
            track: Track(title: "Can I Call You Rose?", artist: "Thee Sacred Souls", duration: .seconds(190), artwork: art),
            playback: .playing(elapsed: .seconds(30), instant: .now, rate: 1))))
        controller.send(.pointerDown(onNotch))
        check(state.page == .music, "yt-rust's song opens on the music page")
        await pause(0.8)
        _ = snapshot("16-ytrust-music-page")
        controller.send(.playlist(.open))
        check(link.lastCommand == .library && link.count == 1 && state.saving.step == .loading,
              "the save chip asks yt-rust for its playlists once")
        let chill = PlaylistChoice(id: "PLchill", title: "Chill")
        let library = YtRustLibrary(
            song: SavableSong(videoID: "dQw4w9WgXcQ", title: "Can I Call You Rose?", artists: ["Thee Sacred Souls"]),
            playlists: [chill, PlaylistChoice(id: "PLgym", title: "Gym"), PlaylistChoice(id: "PLdrive", title: "Night Drive")])
        controller.send(.playlistReply(link.count, .library(library)))
        check(state.saving.step == .choosing(library), "yt-rust's playlists fill the picker")
        await pause(0.6)
        if let pixels = snapshot("17-playlist-picker") {
            check(pixels.share(of: artColour, tolerance: 30) < 0.0005, "the picker covers the music page")
            check(pixels.share(of: (255, 255, 255), tolerance: 40) > 0.002, "the picker shows the playlist names")
        }
        controller.send(.playlist(.choose(chill)))
        check(link.lastCommand == .add(videoID: "dQw4w9WgXcQ", playlistID: "PLchill") && link.count == 2,
              "choosing a playlist sends yt-rust's video id once")
        controller.send(.playlistReply(link.count, .added))
        check(state.saving.step == .saved(chill), "a confirmed add shows the song as saved")
        await pause(0.6)
        if let pixels = snapshot("18-playlist-saved") {
            check(pixels.share(of: artColour, tolerance: 30) > 0.002, "the music page comes back after saving")
        }
        controller.send(.playlist(.open))
        controller.send(.playlistReply(link.count, .failed(.signedOut)))
        await pause(0.6)
        _ = snapshot("19-playlist-signed-out")
        controller.send(.pointerDown(farAway))
        check(state.saving.step == .idle, "closing the notch closes the picker")

        controller.send(.nowPlaying(nil))
        check(state.layout == .music, "a moment of nothing playing does not empty the notch")
        check(await waitFor(4) { state.layout == .dormant && state.media.nowPlaying == nil },
              "then music leaves the notch (the alarm fired)")

        // MARK: The Mac's status

        let gigabyte = 1_073_741_824.0
        /// A reading whose counters went on for `seconds` at this load and these rates since the last one.
        var ticks: [(busy: Double, idle: Double)] = Array(repeating: (0, 0), count: 12)
        var bytes = (received: 0.0, sent: 0.0)
        func reading(after seconds: Double, load: Double, watts: Double?, down: Double, charge: Double = 0.64) -> SystemReading {
            for core in ticks.indices {
                let busy = min(core < 4 ? load * 1.6 : load * 0.7, 1) * seconds * 100
                ticks[core].busy += busy
                ticks[core].idle += seconds * 100 - busy
            }
            bytes.received += down * seconds
            bytes.sent += down / 8 * seconds
            return SystemReading(
                cores: ticks.enumerated().map {
                    CoreTicks(kind: $0 < 4 ? "Efficiency" : "Performance", busy: UInt32($1.busy), idle: UInt32($1.idle))
                },
                memory: MemoryUse(total: 24 * gigabyte, app: (9 + 4 * load) * gigabyte, wired: 3.1 * gigabyte,
                                  compressed: 2.4 * gigabyte, swap: 0.4 * gigabyte, pressure: .normal),
                watts: watts, traffic: ["en0": Traffic(received: UInt32(bytes.received), sent: UInt32(bytes.sent))],
                battery: Battery(charge: charge, source: .battery, isCharging: false, minutesLeft: 139,
                                 cycles: 211, health: 0.93),
                details: SystemDetails(gpu: load / 2, disk: DiskUse(total: 994.7e9, available: 512e9)))
        }
        controller.send(.pointerMoved(onNotch, dragging: false))
        controller.send(.pointerDown(onNotch))
        controller.send(.showPage(.status))
        check(state.page == .status && state.statusPace == .live, "the Status page asks for a reading every second")
        check(state.system.cpu == nil, "a test run reads nothing from this Mac")
        let opened = Instant.now
        for i in 0...60 {
            let wave = 0.5 + 0.5 * sin(Double(i) / 5), spike = i % 17 < 3 ? 0.35 : 0
            controller.send(.system(reading(after: 5, load: 0.12 + 0.3 * wave + spike, watts: 6 + 22 * wave * wave + 30 * spike,
                                            down: 4e5 + 9e6 * spike * wave)), at: opened.advanced(by: .seconds(5 * i)))
        }
        check(state.system.history(of: .cpu).slots.allSatisfy { $0 != nil }, "five minutes of readings fill the chart")
        var accentShare = 0.0
        for (number, metric) in zip(20..., state.system.metrics) {
            controller.send(.showMetric(metric))
            await pause(0.8)
            if let pixels = snapshot("\(number)-status-\(metric)") {
                check(pixels.opaqueShare > expandedShare, "the \(metric) status is drawn on a taller panel")
                accentShare = pixels.share(of: accent, tolerance: 40)
                check(accentShare > 0.0001, "its chart marks now")
            }
        }
        controller.send(.showMetric(.power))
        controller.send(.system(reading(after: 5, load: 0.2, watts: nil, down: 4e5)), at: opened.advanced(by: .seconds(305)))
        check(state.system.powerUsesWatts == false && (state.system.history(of: .power).slots.last ?? nil) == 0.64,
              "without a watt sensor, Power falls back to the battery's charge")
        await pause(0.8)
        _ = snapshot("24b-status-power-battery")
        controller.send(.showMetric(.network))
        controller.send(.system(reading(after: 5, load: 0.2, watts: 9, down: 4e5, charge: 0.08)), at: opened.advanced(by: .seconds(310)))
        await pause(0.8)
        if let pixels = snapshot("25-status-battery-low") {
            check(pixels.share(of: accent, tolerance: 40) > accentShare, "a battery about to run out is in the accent")
        }

        // MARK: Who is using it

        for (number, metric) in zip(26..., state.system.metrics) {
            controller.send(.showMetric(metric))
            check(state.usageRequest == metric, "the Status page asks for the \(metric) apps before the by-app view opens")
            let start = Instant.now
            for step in 0...1 {
                controller.send(.usage(made(metric, step: Double(step))), at: start.advanced(by: .seconds(2 * step)))
            }
            controller.send(.showUsage(true))
            check(state.system.usage?.rows?.first?.name == "Dia", "so the view opens on figures, and ranks them, got \(state.system.usage?.rows?.map(\.name) ?? [])")
            await pause(0.8)
            _ = snapshot("\(number)-apps-\(metric)")
            controller.send(.showUsage(false))
        }
        controller.send(.pointerDown(farAway))
        check(state.usageRequest == nil, "closing the notch stops the reading of processes")
        check(state.statusPace == .background, "closing the notch slows the readings down")

        let real = await SystemReader().read(detailed: true)
        check(real.cores.count == ProcessInfo.processInfo.activeProcessorCount && real.cores.allSatisfy { $0.idle > 0 },
              "the reader finds every core, got \(real.cores.count)")
        check(real.memory.map { (0.05...1).contains($0.usedShare) } == true, "and the memory in use, got \(String(describing: real.memory))")
        check(real.details?.disk.map { $0.available > 0 && $0.available < $0.total } == true,
              "and the disk, got \(String(describing: real.details?.disk))")
        check(!real.traffic.isEmpty, "and a network interface")
        if let watts = real.watts {
            check((0.5...400).contains(watts), "and what the Mac draws, got \(watts) W")
        } else {
            log.append("note this Mac has no power sensor, as in a VM")
        }

        let reader = AppUsageReader()
        for metric in StatusMetric.allCases {
            let spent = cpuSeconds(), began = Instant.now
            var found = 0
            for _ in 0..<5 {
                switch await reader.read(metric).content {
                case .processes(let processes): found = processes.count
                case .apps(let apps): found = apps.count
                }
            }
            let wall = began.duration(to: .now) / 5, cpu = (cpuSeconds() - spent) / 5
            log.append("PERF by-app \(metric): \(found) entries, \(Int(wall / .milliseconds(1))) ms a read, \(Int(cpu * 1000)) ms CPU with its tools")
            // a VM may have no traffic, apps or energy counters
            check(found > 0 || metric == .network || metric == .storage, "the reader lists the \(metric) users")
        }
        if case .processes(let own) = await reader.read(.memory).content {
            check(own.contains { $0.pid == ProcessInfo.processInfo.processIdentifier && $0.app == "Notched" && ($0.memory ?? 0) > 1e6 },
                  "and files this app under its own name, with its footprint")
            check(own.contains { $0.pid == 1 && $0.app == "macOS" && ($0.memory ?? 0) > 0 }, "and root's launchd under macOS")
            check(Set(own.map(\.pid)).count == own.count, "and each process once")
        }

        // MARK: Screens

        let moved = NotchGeometry(screenFrame: g.screenFrame.offsetBy(dx: 0, dy: -200), hardwareNotch: nil)
        controller.send(.screensChanged(moved))
        check(panel.frame == moved.canvas, "a screen change moves the panel to the new canvas")
        controller.send(.screensChanged(g))
        check(panel.frame == g.canvas, "and back")

        // MARK: Right-click menu

        /// The menu a right click on the notch would open. It is only built, never shown.
        func menu() -> NSMenu? {
            NSEvent.mouseEvent(with: .rightMouseDown, location: panel.convertPoint(fromScreen: CGPoint(x: g.notch.midX, y: g.notch.midY)),
                               modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1).flatMap { panel.contentView?.menu(for: $0) }
        }
        func choose(_ title: String) {
            guard let menu = menu(), let index = menu.items.firstIndex(where: { $0.title == title && $0.isEnabled }) else {
                return check(false, "the menu offers \(title)")
            }
            menu.performActionForItem(at: index)
        }
        controller.send(.nowPlaying(song("Menu Song")))
        await pause(0.3)
        check(menu()?.items.map(\.title) == ["Stop Playback", "Set Up Coding Agents…", "Show T3 Code Threads", "Open at Login", "Show Welcome", "Quit Notched"],
              "the menu lists its items in order while something plays, got \(menu()?.items.map(\.title) ?? [])")
        controller.send(.nowPlaying(nil))
        _ = await waitFor { state.media.nowPlaying == nil }
        await pause(0.3)
        check(menu()?.items.map(\.title) == ["Set Up Coding Agents…", "Show T3 Code Threads", "Open at Login", "Show Welcome", "Quit Notched"],
              "with nothing playing it has no Stop Playback, got \(menu()?.items.map(\.title) ?? [])")

        TestHost.answer = .allow
        choose("Show T3 Code Threads")
        check(await waitFor { controller.showsT3Threads }, "the menu enables T3 threads with approval")
        await pause(0.2)
        choose("Show T3 Code Threads")
        check(await waitFor { !controller.showsT3Threads }, "the menu turns T3 threads off without another prompt")

        // The real script from the app, against a home folder in the output directory.
        let home = TestHost.home, manager = FileManager.default
        let settings = home.appendingPathComponent(".claude/settings.json")
        let hooks = home.appendingPathComponent(".codex/hooks.json")
        let installedHelper = home.appendingPathComponent("Library/Application Support/Notched/bin/notched-agent")
        func inHome() -> [String: Data] {
            (manager.enumerator(atPath: home.path)?.allObjects as? [String] ?? []).reduce(into: [:]) {
                $0[$1] = (try? Data(contentsOf: home.appendingPathComponent($1))) ?? Data()
            }
        }
        /// Chooses the menu item, presses a button in the first dialog, and returns the last one.
        func setUp(_ answer: SetupDialog.Button, dialogs: Int) async -> SetupDialog? {
            let before = TestHost.dialogs.count
            TestHost.answer = answer
            choose("Set Up Coding Agents…")
            guard await waitFor(20, { TestHost.dialogs.count == before + dialogs }) else { return nil }
            return TestHost.dialogs.last
        }
        check(await setUp(.addHooks, dialogs: 1)?.title == "No Coding Agents Found" && inHome().isEmpty,
              "with no agent in the home folder the dialog says so and nothing is written")

        let byHand = Data(#"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#.utf8)
        for folder in [settings, hooks] {
            try? manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try? byHand.write(to: settings)
        let untouched = inHome()
        let question = await setUp(.cancel, dialogs: 1)
        check(question?.text.contains("• Claude Code: ~/.claude/settings.json\n• Codex: ~/.codex/hooks.json\n") == true,
              "the dialog names the agents found and their files, got \(question?.text ?? "none")")
        check(inHome() == untouched, "Cancel changes nothing")

        // Codex's program, as far as the helper talks to it: every hook in the file, trusted or not.
        let fake = #"""
        #!/usr/bin/perl
        use strict; use JSON::PP; $| = 1;
        my ($home, %trust) = "$ENV{HOME}/.codex";
        sub slurp { local $/; open my $f, "<", shift or return ""; <$f> }
        while (<STDIN>) {
          my $m = decode_json($_); my $result = {};
          %trust = map { /^(\S+) (\S+)$/ ? ($1, $2) : () } split /\n/, slurp("$home/config.toml");
          if ($m->{method} eq "hooks/list") {
            print encode_json({method => "news", params => {}}), "\n";
            my $all = decode_json(slurp("$home/hooks.json") || "{}")->{hooks} // {};
            $result = {data => [{hooks => [map { my $e = $_; my $h = $all->{$e}[0]{hooks}[0];
              {key => $e, command => $h->{command}, source => "user", currentHash => "hash-$e",
               trustStatus => ($trust{$e} // "") eq "hash-$e" ? "trusted" : "untrusted"} } sort keys %$all]}]};
          } elsif ($m->{method} eq "config/batchWrite") {
            for my $edit (@{$m->{params}{edits}}) {
              if ($edit->{keyPath} =~ /^hooks\.state\."(.*)"$/) { delete $trust{$1} }
              else { $trust{$_} = $edit->{value}{$_}{trusted_hash} for keys %{$edit->{value}} }
            }
            open my $f, ">", "$home/config.toml"; print $f "$_ $trust{$_}\n" for sort keys %trust;
          }
          print encode_json({id => $m->{id}, result => $result}), "\n" if $m->{id};
        }
        """#
        let trusted = home.appendingPathComponent(".codex/config.toml")
        func trustedHooks() -> Int { (try? String(contentsOf: trusted, encoding: .utf8))?.split(separator: "\n").count ?? 0 }
        let unasked = await setUp(.addHooks, dialogs: 2)
        check(unasked?.title == "Hooks Added" && unasked?.text.contains("type /hooks") == true && trustedHooks() == 0,
              "Add Hooks without Codex's program explains its trust step, got \(unasked.map { "\($0)" } ?? "none")")
        manager.createFile(atPath: TestHost.codex.path, contents: Data(fake.utf8), attributes: [.posixPermissions: 0o755])
        let added = await setUp(.addHooks, dialogs: 2)
        check(added?.title == "Hooks Added" && added?.text.contains("/hooks,") == false && trustedHooks() == 9,
              "with it, Codex trusts all nine hooks and no step is left, got \(trustedHooks()), \(added.map { "\($0)" } ?? "none")")
        check([settings, hooks].allSatisfy { (try? String(contentsOf: $0, encoding: .utf8))?.contains("notched-agent") == true },
              "the hooks are in both files")
        check((try? Data(contentsOf: installedHelper)) == (try? Data(contentsOf: helper)) && manager.isExecutableFile(atPath: installedHelper.path),
              "the installed helper is the one from this app")
        check(await setUp(.addHooks, dialogs: 2)?.title == "Hooks Already Added", "adding them again changes nothing")

        let record = home.appendingPathComponent("Library/Application Support/Notched/agents/claude-old.json")
        try? manager.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("{}".utf8).write(to: record)
        let removed = await setUp(.removeHooks, dialogs: 2)
        check(removed?.title == "Hooks Removed" && removed?.text.contains("were deleted") == true && !manager.fileExists(atPath: record.path),
              "Remove Hooks reports the change and deletes the saved session records")
        func json(_ data: Data?) -> NSDictionary? { data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary } }
        check(trustedHooks() == 0, "and Codex forgets that it trusted them")
        check(json(try? Data(contentsOf: settings)) == json(byHand) && !manager.fileExists(atPath: installedHelper.path),
              "the settings are as they were by hand, and the helper is gone")

        try? Data("{ not json".utf8).write(to: hooks)
        let refused = await setUp(.addHooks, dialogs: 2)
        check(refused?.title == "Could Not Add Hooks" && refused?.text.contains("~/.codex/hooks.json cannot be changed") == true,
              "a broken file shows the script's error, got \(refused.map { "\($0)" } ?? "none")")
        check(json(try? Data(contentsOf: settings)) == json(byHand), "and the other agent's file is left alone")

        let login = TestHost.loginItems
        func loginItem() -> NSMenuItem? { menu()?.items.first { $0.title == "Open at Login" } }
        check(loginItem()?.state == .off, "Open at Login starts without a checkmark")
        choose("Open at Login")
        check(login.status == .on && loginItem()?.state == .on, "choosing it registers Notched and checks the item")
        login.status = .off
        check(loginItem()?.state == .off, "a change made in System Settings shows the next time the menu opens")
        login.status = .on
        check(loginItem()?.state == .on, "in both directions")
        choose("Open at Login")
        check(login.status == .off && loginItem()?.state == .off, "choosing it again unregisters Notched")
        login.registered = .needsApproval
        let shown = TestHost.dialogs.count
        TestHost.answer = .openSettings
        choose("Open at Login")
        check(await waitFor { login.openedSettings == 1 } && TestHost.dialogs.dropFirst(shown).map(\.title) == ["macOS Needs Your Approval"],
              "when macOS wants approval, a dialog leads to System Settings")
        check(loginItem()?.state == .off, "and the item stays unchecked")
        login.status = .unavailable
        check(loginItem()?.isEnabled == false && loginItem()?.subtitle == "Move Notched to Applications first",
              "on a disk image the item is greyed out and says why")
        controller.setup.toggleOpenAtLogin()
        check(login.status == .unavailable && TestHost.dialogs.count == shown + 1, "and nothing registers it from there")

        // the same copy on a disk image, with the broken file from above still there
        choose("Show Welcome")
        check(await waitFor { state.welcome?.step == .move }, "Show Welcome brings the tour back, and on a disk image it asks to be moved first")
        await pause(1)
        _ = snapshot("20-tour-move")
        login.status = .off
        controller.setup.willOpen()
        controller.send(.welcome(.skip))
        controller.send(.welcome(.next))
        await pause(1)
        let length = state.focusLength.seconds
        if let view = dial() {
            drag(view, by: -5 * (state.activeRect.width - 40) / 40)
            check(state.focusLength.seconds == length + 5 * 60, "the tour's dial sets the length of a focus, got \(state.focusLength.seconds / 60)")
        } else {
            check(false, "the tour shows its dial")
        }
        controller.send(.welcome(.next))
        controller.send(.welcome(.next))
        await pause(1)
        check(state.welcome?.step == .agents(showingFiles: false) && state.welcome?.setup.agents == [.claude, .codex],
              "with agents on this Mac it offers to connect exactly those")
        _ = snapshot("20-tour-agents")
        let short = state.activeRect.height, unconnected = inHome()
        controller.send(.welcome(.toggleFiles))
        await pause(1)
        check(state.activeRect.height > short && g.canvas.contains(state.activeRect), "Details unfolds the panel to name the files")
        _ = snapshot("20-tour-files")
        check(inHome() == unconnected, "and nothing is written before Connect")
        let dialogs = TestHost.dialogs.count
        controller.send(.welcome(.next))
        check(state.welcome?.step == .connecting, "Connect starts adding the hooks")
        check(await waitFor(10) { TestHost.dialogs.count > dialogs } && TestHost.dialogs.last?.title == "Could Not Add Hooks"
              && state.welcome?.step == .agents(showingFiles: false), "a broken file shows the script's error, and Connect is there to try again")
        try? Data("{}".utf8).write(to: hooks)
        controller.send(.welcome(.next))
        await pause(0.5)
        _ = snapshot("20-tour-connecting")
        check(await waitFor(10) { if case .connected = state.welcome?.step { true } else { false } } && trustedHooks() == 9
              && (try? String(contentsOf: settings, encoding: .utf8))?.contains("notched-agent") == true,
              "then it adds the hooks and Codex trusts them")
        await pause(1.2)
        _ = snapshot("20-tour-connected")
        controller.send(.welcome(.next))
        await pause(1)
        _ = snapshot("20-tour-ready")
        check(!controller.showsT3Threads, "Connect does not grant T3 Code access")
        check(login.status == .off, "Open at login is off until the user turns it on")
        controller.send(.welcome(.next))
        check(state.layout == .dormant && TestHost.toursFinished == 2, "and Done closes it again")

        if let problem = TestHost.savedWindowProblem() {
            check(false, problem)
        } else {
            check(true, "a test run does not restore or save the window")
        }
        if TestHost.focusTakenCount > 0 {
            log.append("note macOS made the background app active \(TestHost.focusTakenCount) time(s); it gave focus straight back")
        }
        finish(log: log, passed: passed, failed: failed, skipped: skipped, output: output)
    }

    /// Made-up figures, so the pictures hold nothing from this Mac and the ranking is known.
    private static func made(_ metric: StatusMetric, step: Double) -> UsageReading {
        let apps = ["Dia", "T3 Code", "macOS", "Spotify", "yt-rust", "Discord", "Notes", "Finder"]
        if metric == .storage {
            return UsageReading(metric: metric, content: .apps(apps.filter { $0 != "macOS" }.enumerated().map {
                InstalledApp(name: $1, bytes: 9e9 / Double($0 + 1))
            } + [InstalledApp(name: "New", bytes: nil)]))
        }
        return UsageReading(metric: metric, content: .processes(apps.enumerated().flatMap { place, app in
            (0..<(place < 3 ? 5 - place : 1)).map { helper in
                let size = 1 / Double((place + 1) * (place + 1))
                return ProcessUsage(pid: Int32(place * 10 + helper), app: app, cpu: step * size, memory: size * 7e8,
                                    energy: step * size * 2, connections: ["a": Carried(received: step * size * 9e5, sent: step * size * 9e4)])
            }
        }), cores: 12)
    }

    /// Processor time this app and the tools it has run have used.
    private static func cpuSeconds() -> Double {
        [RUSAGE_SELF, RUSAGE_CHILDREN].reduce(0) { total, who in
            var usage = rusage()
            getrusage(who, &usage)
            return total + [usage.ru_utime, usage.ru_stime].reduce(0) { $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1e6 }
        }
    }

    /// The live media check, for the Tart VM only (`Scripts/vm-selftest.sh`): the real adapter reads a
    /// fixture player, every transport command must reach it, and the volume must reach CoreAudio.
    /// The fixture appends each command it receives to `NOTCHED_FIXTURE_LOG`.
    static func runLiveMedia(controller: NotchController, output: URL) async {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var log: [String] = []
        var passed = 0, failed = 0
        func check(_ condition: Bool, _ what: String) {
            log.append((condition ? "ok   " : "FAIL ") + what)
            if condition { passed += 1 } else { failed += 1 }
        }
        func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            return condition()
        }
        var state: NotchState { controller.state }

        guard TestHost.isVirtualMac, controller.options.followsRealMedia, let media = controller.media,
              let logPath = ProcessInfo.processInfo.environment["NOTCHED_FIXTURE_LOG"] else {
            check(false, "the live media check runs only in a virtual Mac, with NOTCHED_FIXTURE_LOG set")
            finish(log: log, passed: passed, failed: failed, skipped: 0, output: output)
        }
        func received() -> [String] {
            ((try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func position() -> Double { state.media.nowPlaying.map { Double($0.position(at: .now).components.seconds) } ?? -1 }

        check(await waitFor(15) { state.media.nowPlaying?.player.bundleID == "app.notched.fixture-player" },
              "the adapter reports the fixture player")
        let first = state.media.nowPlaying
        check(first?.track.title == "Fixture Track 1" && first?.track.artist == "Notched Test"
              && first?.track.duration == .seconds(240) && first?.isPlaying == true,
              "with its title, artist and length, playing, got \(String(describing: first?.track))")
        check(first?.player.name == "FixturePlayer", "the player is named after its app, got \(first?.player.name ?? "nil")")
        check(state.layout == .music, "the closed notch shows the music wings")

        controller.send(.media(.togglePlayPause))
        check(await waitFor(5) { received().last == "pause" }, "play/pause reaches the player as pause")
        try? await Task.sleep(for: .seconds(2.5))
        check(state.media.nowPlaying?.isPlaying == false, "the player's own report keeps it paused after the timeout")
        controller.send(.media(.togglePlayPause))
        check(await waitFor(5) { received().last == "play" }, "and again as play")
        controller.send(.media(.next))
        check(await waitFor(5) { received().last == "next" && state.media.nowPlaying?.track.title == "Fixture Track 2" },
              "next reaches the player and the new track shows")
        controller.send(.media(.previous))
        check(await waitFor(5) { received().last == "previous" && state.media.nowPlaying?.track.title == "Fixture Track 1" },
              "previous reaches the player")
        controller.send(.media(.seek(to: .seconds(90))))
        check(await waitFor(5) { received().last == "seek 90.0" }, "a seek reaches the player at 90 s")
        try? await Task.sleep(for: .seconds(2.5))
        check((90...95).contains(position()), "the player's own report puts it at 90 s, got \(position()) s")
        controller.send(.media(.stop))
        check(await waitFor(5) { received().last == "stop" }, "stop reaches the player")
        check(media.count == 6, "six commands, each sent once, got \(media.count)")

        final class Box { var volume: OutputVolume? }
        let device = Box()
        let probe = SystemVolume { device.volume = $0 }
        probe.start()
        if let start = state.media.volume {
            let target = start.level > 0.5 ? 0.25 : 0.75
            controller.send(.media(.setVolume(target)))
            check(await waitFor(3) { device.volume.map { abs($0.level - target) < 0.02 && !$0.isMuted } == true },
                  "the slider sets the device's volume to \(target), CoreAudio reads \(String(describing: device.volume))")
            controller.send(.media(.setVolume(start.level)))
        } else {
            check(false, "CoreAudio reports a settable output volume in the VM")
        }
        finish(log: log, passed: passed, failed: failed, skipped: 0, output: output)
    }

    private static func finish(log: [String], passed: Int, failed: Int, skipped: Int, output: URL) -> Never {
        let lines = log + ["RESULT pass=\(passed) fail=\(failed) skip=\(skipped)"]
        try? (lines.joined(separator: "\n") + "\n").write(to: output.appendingPathComponent("result.txt"),
                                                          atomically: true, encoding: .utf8)
        exit(failed == 0 ? 0 : 1)
    }

    /// A database as T3 Code leaves it, with one chat at work and the agents it started all finished, latest first.
    private static func writeT3(_ store: T3Store, chat: String, folder: String, agents: [String]) -> Bool {
        func time(_ ago: Double) -> String {
            Date(timeIntervalSinceNow: -ago).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        var sql = """
            CREATE TABLE projection_projects (project_id, workspace_root);
            CREATE TABLE orchestration_v2_projection_threads (thread_id, project_id, title, created_at, updated_at, deleted_at);
            CREATE TABLE orchestration_v2_projection_runs (run_id, thread_id, ordinal, status, requested_at, completed_at);
            CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id, thread_id, driver, updated_at, payload_json);
            CREATE TABLE orchestration_v2_projection_subagents (subagent_id, thread_id, driver, provider_thread_id,
              child_thread_id, origin, status, started_at, completed_at, payload_json);
            INSERT INTO projection_projects VALUES ('p', '\(folder)');
            INSERT INTO orchestration_v2_projection_threads VALUES ('chat', 'p', '\(chat)', '\(time(9000))', '\(time(1))', NULL);
            INSERT INTO orchestration_v2_projection_runs VALUES ('r', 'chat', 1, 'running', '\(time(60))', NULL);
            INSERT INTO orchestration_v2_projection_provider_threads VALUES
              ('pt', 'chat', 'claudeAgent', '\(time(60))', '{"nativeThreadRef":{"nativeId":"t3-chat"}}');
            """
        for (i, title) in agents.enumerated() {
            let ended = time(Double(i + 1) * 900)
            sql += """
                INSERT INTO orchestration_v2_projection_threads VALUES ('a\(i)', 'p', '\(title)', '\(ended)', '\(ended)', NULL);
                INSERT INTO orchestration_v2_projection_subagents VALUES ('s\(i)', 'chat', 'claudeAgent', NULL, 'a\(i)',
                  'app_owned', 'completed', '\(ended)', '\(ended)', '{}');
                """
        }
        let directory = store.database.deletingLastPathComponent()
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil,
              sqlite3_open(store.database.path, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { return false }
        // this process stands in for T3 Code's server
        let runtime = Data(#"{"pid":\#(getpid()),"startedAt":"\#(time(0))"}"#.utf8)
        return (try? runtime.write(to: directory.appendingPathComponent("server-runtime.json"))) != nil
    }

    private static func percent(_ share: Double) -> String { String(format: "%.1f%%", share * 100) }
}

/// A snapshot redrawn into a plain 8-bit sRGB bitmap, so colours compare with known values.
private struct Pixels {
    /// A 64-pixel square of one colour, as PNG bytes: stand-in artwork.
    static func squarePNG(colour: (UInt8, UInt8, UInt8)) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: CGFloat(colour.0) / 255, green: CGFloat(colour.1) / 255,
                                     blue: CGFloat(colour.2) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    let width: Int
    let height: Int
    let bytes: [UInt8]
    private let image: CGImage

    init?(_ source: CGImage) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = source.width, height = source.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> CGImage? in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()
        }
        guard let drawn, width > 0, height > 0 else { return nil }
        self.width = width
        self.height = height
        bytes = buffer
        image = drawn
    }

    func png() throws -> Data {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    var opaqueShare: Double {
        var opaque = 0
        for alpha in stride(from: 3, to: bytes.count, by: 4) where bytes[alpha] > 245 { opaque += 1 }
        return Double(opaque) / Double(width * height)
    }

    /// The share of opaque pixels within `tolerance` of `colour`. Transparent pixels never match.
    func share(of colour: (UInt8, UInt8, UInt8), tolerance: Int = 10) -> Double {
        var count = 0
        for index in stride(from: 0, to: bytes.count, by: 4) where bytes[index + 3] > 245 {
            if abs(Int(bytes[index]) - Int(colour.0)) <= tolerance,
               abs(Int(bytes[index + 1]) - Int(colour.1)) <= tolerance,
               abs(Int(bytes[index + 2]) - Int(colour.2)) <= tolerance {
                count += 1
            }
        }
        return Double(count) / Double(width * height)
    }
}
#endif
