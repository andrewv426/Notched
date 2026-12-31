import CoreGraphics
import Testing
@testable import NotchedCore

private let t0 = ContinuousClock.now
private let geometry = NotchGeometry(
    screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    hardwareNotch: CGRect(x: 662, y: 950, width: 188, height: 32)
)
private let farAway = CGPoint(x: 100, y: 100)
private let done = HookRun(succeeded: true, output: "approved the hooks in Codex\n", error: "")

private func found(_ agents: AgentTool...) -> HookSetup {
    let lines = agents.map { "\($0.rawValue)\toff\t/Users/me/.\($0.rawValue)/hooks.json" }
    return HookSetup(listing: HookRun(succeeded: true, output: lines.joined(separator: "\n"), error: ""), home: "/Users/me")
}

private func touring(_ setup: HookSetup, staysHere: Bool = true, pressing presses: Int = 0) -> NotchState {
    var s = NotchState(geometry: geometry, now: t0)
    s.reduce(.welcome(.begin(setup, staysHere: staysHere)), at: t0)
    for _ in 0..<presses { s.reduce(.welcome(.next), at: t0) }
    return s
}

@Suite struct WelcomeTests {
    @Test func itStaysOpenUntilItIsDone() {
        var s = touring(found())
        #expect(s.layout == .expanded)
        s.reduce(.pointerMoved(CGPoint(x: 756, y: 860), dragging: false), at: t0)
        s.reduce(.pointerMoved(farAway, dragging: false), at: t0)
        #expect(!s.capturesPointer && s.nextDeadline == nil)
        s.reduce(.pointerDown(farAway), at: t0)
        s.reduce(.tick, at: t0.advanced(by: .seconds(60)))
        #expect(s.welcome?.step == .hello)

        s.reduce(.welcome(.skip), at: t0)
        #expect(s.welcome?.step == .ready)
        s.reduce(.welcome(.next), at: t0)
        #expect(s.layout == .dormant && s.welcome == nil)
        // and the notch is its usual self after it
        s.reduce(.pointerDown(CGPoint(x: 756, y: 970)), at: t0)
        s.reduce(.pointerDown(farAway), at: t0)
        #expect(s.layout == .dormant)
    }

    @Test func withoutAgentsItOffersNone() {
        let s = touring(found(), pressing: 3)
        #expect(s.welcome?.step == .ready)
    }

    @Test func nothingIsAskedForBeforeConnect() {
        var s = touring(found(.claude, .codex), pressing: 3)
        #expect(s.welcome?.step == .agents(showingFiles: false))
        #expect(s.welcome?.request == nil)
        s.reduce(.welcome(.next), at: t0)
        #expect(s.welcome?.request == found(.claude, .codex))
        // a second click while it works changes nothing
        let working = s
        s.reduce(.welcome(.next), at: t0)
        #expect(s == working)
        s.reduce(.welcome(.hooksAdded(done)), at: t0)
        #expect(s.welcome?.step == .connected(done))
        #expect(s.welcome?.request == nil)
    }

    @Test func notNowLeavesTheAgentsAlone() {
        var s = touring(found(.claude), pressing: 3)
        s.reduce(.welcome(.skip), at: t0)
        #expect(s.welcome?.step == .ready)
        #expect(s.welcome?.request == nil)
    }

    @Test func afterAFailureConnectCanBeTriedAgain() {
        var s = touring(found(.claude), pressing: 4)
        s.reduce(.welcome(.hooksAdded(HookRun(succeeded: false, output: "", error: "no"))), at: t0)
        #expect(s.welcome?.step == .agents(showingFiles: false))
        s.reduce(.welcome(.next), at: t0)
        #expect(s.welcome?.request != nil)
    }

    @Test func anAnswerThatComesAfterTheTourIsIgnored() {
        var s = touring(found(.claude), pressing: 3)
        s.reduce(.welcome(.skip), at: t0)
        s.reduce(.welcome(.next), at: t0)
        let closed = s
        s.reduce(.welcome(.hooksAdded(done)), at: t0)
        #expect(s == closed)
    }

    @Test func aCopyOnADiskImageAsksToBeMovedFirst() {
        var s = touring(found(), staysHere: false)
        #expect(s.welcome?.step == .move)
        s.reduce(.welcome(.skip), at: t0)
        #expect(s.welcome?.step == .hello)
    }

    @Test func detailsUnfoldThePanelWithinTheCanvas() {
        var s = touring(found(.claude, .codex, .cursor, .antigravity), pressing: 3)
        let folded = s.activeRect
        s.reduce(.welcome(.toggleFiles), at: t0)
        #expect(s.activeRect.height > folded.height && s.activeRect.maxY == folded.maxY)
        #expect(geometry.canvas.contains(s.activeRect))
        s.reduce(.welcome(.toggleFiles), at: t0)
        #expect(s.activeRect == folded)
    }

    @Test func itLeavesARunningTimerAlone() {
        var s = NotchState(geometry: geometry, now: t0)
        s.reduce(.run(TimerDuration(seconds: 60)!, .rest), at: t0)
        let countdown = s.countdown
        s.reduce(.welcome(.begin(found(), staysHere: true)), at: t0)
        #expect(s.countdown == countdown && s.selection == .rest)
    }

    @Test func aTimerThatFinishedStillPulsesAfterIt() {
        var s = NotchState(geometry: geometry, now: t0)
        s.reduce(.run(TimerDuration(seconds: 1)!, .focus), at: t0)
        let later = t0.advanced(by: .seconds(2))
        s.reduce(.tick, at: later)
        s.reduce(.welcome(.begin(found(), staysHere: true)), at: later)
        s.reduce(.welcome(.skip), at: later)
        s.reduce(.welcome(.next), at: later)
        #expect(s.layout == .alert)
    }
}

@Suite struct WelcomeWording {
    @Test func theOfferNamesCodexsApprovalOnlyWithCodex() {
        #expect(found(.claude, .codex).offer == "Adds a hook to each and approves it in Codex.")
        #expect(found(.claude, .cursor).offer == "Adds a hook to each.")
        #expect(found(.codex).offer == "Adds a hook to Codex and approves it there.")
        #expect(found(.cursor).offer == "Adds a hook to Cursor.")
    }

    @Test func theFilesIncludeWhereCodexKeepsItsTrust() {
        #expect(found(.claude, .codex, .cursor).paths == [
            "~/.claude/hooks.json", "~/.codex/hooks.json", "~/.codex/config.toml", "~/.cursor/hooks.json",
        ])
    }
}
