import CoreGraphics
import Foundation
import Testing
@testable import NotchedCore

private let t0 = ContinuousClock.now
private let wall0 = 1_800_000_000.0
private let geometry = NotchGeometry(
    screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    hardwareNotch: CGRect(x: 662, y: 950, width: 188, height: 32)
)
private let onNotch = CGPoint(x: 756, y: 970)
private let farAway = CGPoint(x: 100, y: 100)
private let context = HookContext(tool: .claude, pid: 4242, pidStart: 1_799_999_000.5, host: "com.apple.Terminal")

private func secs(_ s: Double) -> Instant { t0.advanced(by: .seconds(s)) }

/// A session whose status began `since` seconds after t0, observed at t0 + `seen`.
private func session(_ name: String, _ status: AgentStatus, since: Double = 1, at seen: Double = 1,
                     liveness: Liveness = .alive, cwd: String = "/Users/me/src/Notched") -> AgentSession {
    let record = AgentRecord(tool: .claude, session: name, cwd: cwd, status: status, toolName: "Bash",
                             since: wall0 + since, updated: wall0 + since, ended: false,
                             pid: 1, pidStart: 1, host: "com.t3tools.t3code")
    return AgentSession(record: record, liveness: liveness, wallNow: wall0 + seen, now: secs(seen))
}

private func id(_ name: String) -> AgentSessionID { AgentSessionID(tool: .claude, session: name) }

private func launched() -> NotchState { NotchState(geometry: geometry, now: t0) }

@Suite struct Hooks {
    private func run(_ events: [HookInput], wall: Double = wall0) -> AgentRecord? {
        var record: AgentRecord?
        for (i, e) in events.enumerated() {
            record = HookMapping.next(e, previous: record, context: context, wallNow: wall + Double(i)) ?? record
        }
        return record
    }

    /// A Claude Code hook as it arrives on stdin.
    private func event(_ name: String, tool: String? = nil, type: String? = nil, agent: String? = nil,
                       prompt: String? = nil) -> HookInput {
        var json: [String: String] = ["session_id": "s1", "hook_event_name": name, "cwd": "/Users/me/src/Notched"]
        json["tool_name"] = tool
        json["notification_type"] = type
        json["agent_id"] = agent
        json["prompt"] = prompt
        return HookInput.parse(try! JSONEncoder().encode(json), tool: .claude)!
    }

    private func parse(_ tool: AgentTool, _ json: String, event: String? = nil) -> HookInput? {
        HookInput.parse(Data(json.utf8), tool: tool, event: event)
    }

    private func status(_ tool: AgentTool, _ json: String, event: String? = nil) -> AgentStatus? {
        parse(tool, json, event: event).flatMap { HookMapping.next($0, previous: nil, context: context, wallNow: wall0) }?.status
    }

    @Test(arguments: [
        ("UserPromptSubmit", nil, nil, AgentStatus.working),
        ("PreToolUse", "Bash", nil, .working),
        ("PreToolUse", "AskUserQuestion", nil, .question),
        ("PreToolUse", "ExitPlanMode", nil, .question),
        ("PermissionRequest", "Bash", nil, .permission),
        ("Notification", nil, "permission_prompt", .permission),
        ("Notification", nil, "elicitation_dialog", .question),
        ("Notification", nil, "agent_needs_input", .question),
        ("PostToolUse", "Bash", nil, .working),
        ("PostToolUseFailure", "Bash", nil, .working),
        ("PermissionDenied", "Bash", nil, .working),
        ("Stop", nil, nil, .done),
        ("StopFailure", nil, nil, .failed),
    ] as [(String, String?, String?, AgentStatus)])
    func eachClaudeEventMapsToItsStatus(name: String, tool: String?, type: String?, status: AgentStatus) {
        let record = HookMapping.next(event(name, tool: tool, type: type), previous: nil, context: context, wallNow: wall0)
        #expect(record?.status == status)
        #expect(record?.pid == 4242 && record?.host == "com.apple.Terminal" && record?.ended == false)
    }

    @Test func idleAndUnknownEventsWriteNothing() {
        #expect(parse(.claude, #"{"session_id":"s1","hook_event_name":"Notification","notification_type":"idle_prompt"}"#) == nil)
        #expect(parse(.claude, #"{"session_id":"s1","hook_event_name":"SubagentStop"}"#) == nil)
        #expect(HookMapping.next(event("SessionEnd"), previous: nil, context: context, wallNow: wall0) == nil)
    }

    @Test func claudeCodeJSONIsRead() {
        let json = #"{"session_id":"abc-123","transcript_path":"/x","cwd":"/r","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}"#
        #expect(parse(.claude, json) == HookInput(sessionID: "abc-123", event: .toolStarted("Bash"), cwd: "/r", toolDetail: "ls"))
    }

    @Test(arguments: [
        (#"{"session_id":"thr_1","cwd":"/r","hook_event_name":"UserPromptSubmit","model":"gpt","turn_id":"t1","prompt":"hi"}"#, AgentStatus.working),
        (#"{"session_id":"thr_1","cwd":"/r","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}"#, .working),
        (#"{"session_id":"thr_1","cwd":"/r","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"description":null}}"#, .permission),
        (#"{"session_id":"thr_1","cwd":"/r","hook_event_name":"PostToolUse","tool_name":"apply_patch","tool_response":"ok"}"#, .working),
        (#"{"session_id":"thr_1","cwd":"/r","hook_event_name":"Stop","stop_hook_active":false,"last_assistant_message":"Done."}"#, .done),
        (#"{"session_id":"thr_1","cwd":"/r","hook_event_name":"Interrupt"}"#, .done),
    ] as [(String, AgentStatus)])
    func codexEventsMapToTheirStatus(json: String, status: AgentStatus) {
        #expect(self.status(.codex, json) == status)
        #expect(parse(.codex, json)?.cwd == "/r")
    }

    @Test(arguments: [
        (#"{"conversation_id":"c-1","generation_id":"g","hook_event_name":"beforeSubmitPrompt","workspace_roots":["/w"],"prompt":"hi"}"#, AgentStatus.working),
        (#"{"conversation_id":"c-1","session_id":"c-1","hook_event_name":"preToolUse","workspace_roots":["/w"],"tool_name":"Shell"}"#, .working),
        (#"{"conversation_id":"c-1","hook_event_name":"postToolUse","workspace_roots":["/w"],"tool_name":"Read"}"#, .working),
        (#"{"conversation_id":"c-1","hook_event_name":"stop","workspace_roots":["/w"],"status":"completed","loop_count":0}"#, .done),
        (#"{"conversation_id":"c-1","hook_event_name":"stop","workspace_roots":["/w"],"status":"aborted","loop_count":0}"#, .done),
        (#"{"conversation_id":"c-1","hook_event_name":"stop","workspace_roots":["/w"],"status":"error","loop_count":0}"#, .failed),
    ] as [(String, AgentStatus)])
    func cursorEventsMapToTheirStatus(json: String, status: AgentStatus) {
        #expect(self.status(.cursor, json) == status)
        #expect(parse(.cursor, json)?.sessionID == "c-1" && parse(.cursor, json)?.cwd == "/w")
    }

    @Test(arguments: [
        (#"{"conversationId":"a-1","hookEventName":"PreInvocation","cwd":"/a","invocationNum":1}"#, AgentStatus.working),
        (#"{"conversationId":"a-1","hookEventName":"PostToolUse","cwd":"/a","toolCall":{"id":"1","name":"run_command","args":{}}}"#, .working),
        (#"{"conversationId":"a-1","hookEventName":"Stop","cwd":"/a","terminationReason":"NO_TOOL_CALL","fullyIdle":true}"#, .done),
        (#"{"conversationId":"a-1","hookEventName":"Stop","cwd":"/a","terminationReason":"USER_CANCELED"}"#, .done),
        (#"{"conversationId":"a-1","hookEventName":"Stop","cwd":"/a","terminationReason":"ERROR","error":"quota"}"#, .failed),
    ] as [(String, AgentStatus)])
    func antigravityEventsMapToTheirStatus(json: String, status: AgentStatus) {
        #expect(self.status(.antigravity, json) == status)
    }

    @Test func antigravityToolNamesAndTheEventFromTheCommandLine() {
        let post = parse(.antigravity, #"{"conversationId":"a-1","workspacePaths":["/a"],"toolCall":{"name":"edit_file"}}"#,
                         event: "PostToolUse")
        #expect(post == HookInput(sessionID: "a-1", event: .toolFinished("edit_file"), cwd: "/a"))
        #expect(parse(.antigravity, #"{"conversationId":"a-1"}"#) == nil)
    }

    @Test func aPayloadWithoutASessionOrFromTheWrongAgentWritesNothing() {
        #expect(parse(.codex, #"{"hook_event_name":"Stop"}"#) == nil)
        #expect(parse(.cursor, #"{"session_id":"s","hook_event_name":"Stop"}"#) == nil)
        #expect(parse(.claude, "not json") == nil)
    }

    @Test func onlyCodexAndAntigravityGetAReply() {
        #expect(AgentTool.allCases.filter { $0.hookReply != nil } == [.codex, .antigravity])
    }

    @Test func repeatingAStatusKeepsWhenItBegan() {
        let r = run([event("UserPromptSubmit", prompt: "  Update   the notch\nplease  "),
                     event("PreToolUse", tool: "Read"), event("PostToolUse", tool: "Read"),
                     event("PreToolUse", tool: "Bash")])
        #expect(r?.since == wall0)
        #expect(r?.updated == wall0 + 3)
        #expect(r?.toolName == "Bash")
        #expect(r?.promptPreview == "Update the notch please")
    }

    @Test func aNewStatusStartsANewSince() {
        let r = run([event("UserPromptSubmit"), event("Stop")])
        #expect(r?.status == .done && r?.since == wall0 + 1)
    }

    @Test func aPermissionNotificationNamesTheToolJustStarted() {
        let r = run([event("PreToolUse", tool: "Bash"), event("Notification", type: "permission_prompt")])
        #expect(r?.status == .permission && r?.toolName == "Bash")
    }

    @Test func sessionEndKeepsTheFinishedTurn() {
        let r = run([event("UserPromptSubmit"), event("Stop"), event("SessionEnd")])
        #expect(r?.status == .done && r?.ended == true && r?.since == wall0 + 1)
    }

    @Test func aBackgroundSubagentDoesNotReopenAFinishedTurn() {
        let r = run([event("UserPromptSubmit"), event("Stop"), event("PostToolUse", tool: "Bash", agent: "a1"),
                     event("PreToolUse", tool: "Read", agent: "a1")])
        #expect(r?.status == .done)
        let asking = run([event("Stop"), event("PermissionRequest", tool: "Bash", agent: "a1")])
        #expect(asking?.status == .permission)
    }

    @Test func aNewPromptAfterTheProcessEndedIsAliveAgain() {
        let r = run([event("UserPromptSubmit", prompt: "Old prompt"), event("Stop"), event("SessionEnd"),
                     event("UserPromptSubmit", prompt: String(repeating: "notch ", count: 30))])
        #expect(r?.status == .working && r?.ended == false)
        #expect(r?.promptPreview == String(repeating: "notch ", count: 18) + "notch…")
    }

    @Test(arguments: [
        (#"curl -H "Authorization: Bearer abc.def" https://x.dev"#, #"curl -H "Authorization: …" https://x.dev"#),
        (#"AUTH='Bearer abc123' ./run"#, "AUTH='Bearer …' ./run"),
        ("GITHUB_TOKEN=abc AWS_SECRET_ACCESS_KEY='a b' npm publish", "GITHUB_TOKEN=… AWS_SECRET_ACCESS_KEY=… npm publish"),
        ("tool login --password hunter2 --api-key=abc -v", "tool login --password … --api-key=… -v"),
        (#"curl -d "{\"password\":\"hunter2\",\"a\":1}" x.dev"#, #"curl -d "{\"password\":…,\"a\":1}" x.dev"#),
        ("curl 'https://x.dev/?access_token=abc&page=2'", "curl 'https://x.dev/?access_token=…&page=2'"),
        ("curl -u me:hunter2 x.dev", "curl -u me:… x.dev"),
        ("psql postgres://me:hunter2@db.dev/app", "psql postgres://me:…@db.dev/app"),
        ("use sk-example-example-example now", "use sk-… now"),
    ])
    func secretsNeverReachARecord(command: String, shown: String) throws {
        let payload: [String: Any] = ["session_id": "s1", "hook_event_name": "PreToolUse", "tool_name": "Bash",
                                      "tool_input": ["command": command]]
        let input = HookInput.parse(try JSONSerialization.data(withJSONObject: payload), tool: .claude)
        #expect(input?.toolDetail == shown)
        #expect(event("UserPromptSubmit", prompt: command).promptPreview == shown)
    }

    @Test(arguments: [
        "Fix the token refresh when a password is wrong",
        "if token == nil return",
        "add bearer authentication and a basic keyboard shortcut",
        "open http://localhost:3000/a@b --user me && npx tsx sk-1.ts",
    ])
    func ordinaryTextIsLeftAlone(text: String) {
        #expect(event("UserPromptSubmit", prompt: text).promptPreview == text)
    }

    @Test(arguments: [
        ("Fixed the retry loop.\n\nDetails follow.", "Fixed the retry loop."),
        ("## Summary\n\n**Fixed** the `retry` loop in [Retry.swift](/a/Retry.swift:4).", "Fixed the retry loop in Retry.swift."),
        ("```\nlet a = 1\n```\n![shot](a.png)\n| a | b |\n- Added a test", "Added a test"),
        ("# Done", "Done"),
        ("Set API_TOKEN=abc123 in CI", "Set API_TOKEN=… in CI"),
    ])
    func aFinishedTurnSaysWhatItCameTo(message: String, shown: String) throws {
        for tool in [AgentTool.claude, .codex] {
            let payload = ["session_id": "s1", "hook_event_name": "Stop", "last_assistant_message": message]
            #expect(HookInput.parse(try JSONSerialization.data(withJSONObject: payload), tool: tool)?.brief == shown)
        }
    }

    @Test func aQuestionAPlanAndACommandSayWhatTheyAreAbout() {
        func parsed(_ event: String, _ tool: String, _ input: String) -> HookInput? {
            HookInput.parse(Data(#"{"session_id":"s1","hook_event_name":"\#(event)","tool_name":"\#(tool)","tool_input":\#(input)}"#.utf8), tool: .claude)
        }
        let question = parsed("PreToolUse", "AskUserQuestion", #"{"questions":[{"question":"Which one?","multiSelect":true,"options":[{"label":"A","description":"The first"},{"label":"B"}]}]}"#)
        #expect(question?.brief == "Which one?")
        #expect(question?.questions == [AgentQuestion(text: "Which one?", choices: [.init(label: "A", detail: "The first"), .init(label: "B")],
                                                      takesSeveral: true)])
        #expect(parsed("PreToolUse", "ExitPlanMode", ##"{"plan":"# Refactor auth\n\n1. Extract the client"}"##)?.brief
                == "Refactor auth: Extract the client")
        let command = parsed("PermissionRequest", "Bash", #"{"command":"git push","description":"Publish the branch"}"#)
        #expect(command?.brief == "Publish the branch" && command?.toolDetail == "git push")
    }

    @Test func aNotificationDoesNotForgetTheQuestion() {
        let asked = HookInput(sessionID: "s1", event: .question("AskUserQuestion"), brief: "Which one?",
                              questions: [AgentQuestion(text: "Which one?")])
        var r = run([asked])
        r?.replyToken = "tok"
        let context = HookContext(tool: .claude, pid: nil, pidStart: nil, host: nil)
        let notified = HookMapping.next(HookInput(sessionID: "s1", event: .question(nil)), previous: r, context: context, wallNow: wall0 + 9)
        #expect(notified?.brief == "Which one?" && notified?.questions?.count == 1 && notified?.replyToken == "tok")
        let after = HookMapping.next(HookInput(sessionID: "s1", event: .toolFinished("AskUserQuestion")), previous: r, context: context, wallNow: wall0 + 9)
        #expect(after?.brief == nil && after?.questions == nil && after?.replyToken == nil)
    }

    @Test func onlySafeSessionIdsBecomeFileNames() {
        #expect(AgentRecord.fileName(tool: .claude, session: "6f1c-AB_9") == "claude-6f1c-AB_9.json")
        #expect(AgentRecord.fileName(tool: .claude, session: "../../etc") == nil)
        #expect(AgentRecord.fileName(tool: .claude, session: "") == nil)
    }

    @Test func theInboxIsOverriddenByTheEnvironment() {
        let home = URL(fileURLWithPath: "/Users/me")
        #expect(AgentInboxPath.directory(environment: [:], home: home).path == "/Users/me/Library/Application Support/Notched/agents")
        #expect(AgentInboxPath.directory(environment: ["NOTCHED_AGENT_INBOX": "/tmp/x"], home: home).path == "/tmp/x")
    }
}

@Suite struct Records {
    private func record(_ status: AgentStatus, since: Double, ended: Bool = false) -> AgentRecord {
        AgentRecord(tool: .claude, session: "s", cwd: nil, status: status, toolName: nil, since: wall0 + since,
                    updated: wall0 + since, ended: ended, pid: 1, pidStart: 1, host: nil)
    }

    @Test func wallClockBecomesInstantsAtTheBoundary() {
        let s = AgentSession(record: record(.working, since: 10), liveness: .alive, wallNow: wall0 + 70, now: secs(100))
        #expect(s.since == secs(40))
        let future = AgentSession(record: record(.working, since: 200), liveness: .alive, wallNow: wall0 + 70, now: secs(100))
        #expect(future.since == secs(100))
    }

    @Test func anAbsurdTimeInARecordIsOnlyLongAgo() {
        let s = AgentSession(record: record(.working, since: -1e300), liveness: .alive, wallNow: wall0, now: t0)
        #expect(Int(s.since.duration(to: t0).seconds) > 0)
    }

    @Test func endedCountsAsExited() {
        let s = AgentSession(record: record(.working, since: 0, ended: true), liveness: .alive, wallNow: wall0, now: t0)
        #expect(s.liveness == .exited)
    }

    @Test func garbageIsWhatCanNeverShowAgain() {
        #expect(record(.done, since: 0).isGarbage(liveness: .exited, wallNow: wall0))
        #expect(!record(.done, since: 0).isGarbage(liveness: .alive, wallNow: wall0 + 100_000))
        #expect(record(.failed, since: 0).isGarbage(liveness: .untracked, wallNow: wall0 + 6 * 3600))
        #expect(record(.working, since: 0).isGarbage(liveness: .exited, wallNow: wall0))
        #expect(record(.permission, since: 0, ended: true).isGarbage(liveness: .alive, wallNow: wall0))
        #expect(!record(.working, since: 0).isGarbage(liveness: .alive, wallNow: wall0 + 100_000))
        #expect(!record(.working, since: 0).isGarbage(liveness: .untracked, wallNow: wall0 + 6 * 3600 - 1))
        #expect(record(.working, since: 0).isGarbage(liveness: .untracked, wallNow: wall0 + 6 * 3600))
    }
}

@Suite struct AgentsInTheNotch {
    @Test func busyAgentsShowWingsAndASnapshotIsIdempotent() {
        var s = launched()
        s.reduce(.agents([session("a", .working), session("b", .working)]), at: secs(1))
        #expect(s.layout == .peek)
        #expect(s.wings == [.agentsBusy(count: 2)])
        let before = s
        s.reduce(.agents([session("a", .working), session("b", .working)]), at: secs(1))
        #expect(s == before)
        s.reduce(.agents([]), at: secs(2))
        #expect(s.layout == .dormant)
    }

    @Test func doneStaysThroughOpeningTheNotchUntilDismissed() {
        var s = launched()
        s.reduce(.agents([session("a", .working)]), at: secs(1))
        s.reduce(.agents([session("a", .done, since: 60, at: 60)]), at: secs(60))
        #expect(s.layout == .callout)
        guard case .agentAttention(let top, others: 0) = s.wings.first else { Issue.record("\(s.wings)"); return }
        #expect(top.id == id("a") && top.project == "Notched")

        s.reduce(.pointerDown(onNotch), at: secs(700))
        #expect(s.page == .agents)
        #expect(s.agents.attention.map(\.id) == [id("a")])
        s.reduce(.pointerDown(farAway), at: secs(701))
        #expect(s.layout == .callout)
        #expect(s.agents.toReview.map(\.id) == [id("a")])

        s.reduce(.pointerDown(onNotch), at: secs(800))
        s.reduce(.agentDismissed(id("a")), at: secs(801))
        #expect(s.surface.isOpen)
        #expect(s.agents.visible.isEmpty)
        s.reduce(.pointerDown(farAway), at: secs(802))
        #expect(s.layout == .dormant)

        s.reduce(.agents([session("a", .done, since: 60, at: 900)]), at: secs(900))
        #expect(s.agents.visible.isEmpty)
        s.reduce(.agents([session("a", .working, since: 1000, at: 1000)]), at: secs(1000))
        #expect(s.layout == .peek)
    }

    @Test func aFinishedTurnNeverExpiresWhileItsAgentRuns() {
        var s = launched()
        s.reduce(.agents([session("a", .done, since: 10, at: 10), session("f", .failed, since: 10, at: 10)]), at: secs(10))
        #expect(s.nextDeadline == nil)
        s.reduce(.tick, at: secs(10 * 3600))
        #expect(s.layout == .callout)
        #expect(s.agents.visible.count == 2)
    }

    @Test func dismissedNeedsInputStaysButGivesUpTheWings() {
        var s = launched()
        s.reduce(.agents([session("a", .permission)]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        s.reduce(.pointerDown(farAway), at: secs(3))
        #expect(s.layout == .callout)
        s.reduce(.agentDismissed(id("a")), at: secs(4))
        #expect(s.wings == [.agentsBusy(count: 1)])
        #expect(s.agents.tone == .permission)
        #expect(s.agents.toReview.map(\.id) == [id("a")])
        s.reduce(.agents([session("a", .permission, since: 5, at: 5)]), at: secs(5))
        #expect(s.layout == .callout)
    }

    @Test func clearRemovesEveryFinishedTurnAndNothingElse() {
        var s = launched()
        s.reduce(.agents([session("d", .done), session("f", .failed), session("q", .question), session("w", .working)]),
                 at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        s.reduce(.agentsFinishedCleared, at: secs(3))
        #expect(s.agents.visible.map(\.id.session) == ["q", "w"])
        #expect(s.agents.attention.map(\.id) == [id("q")])
        s.reduce(.agentDismissed(id("w")), at: secs(4))
        #expect(s.agents.visible.map(\.id.session) == ["q", "w"])
    }

    @Test func turnsFinishedBeforeLaunchDoNotPulse() {
        var s = NotchState(geometry: geometry, now: secs(100))
        s.reduce(.agents([session("old", .done, since: 50, at: 100), session("ask", .question, since: 50, at: 100)]), at: secs(100))
        #expect(s.agents.visible.map(\.id) == [id("ask")])
        #expect(s.layout == .callout)
    }

    @Test func sessionsWhoseAgentIsGoneLeaveWhateverTheirStatus() {
        var s = launched()
        s.reduce(.agents([session("w", .working, liveness: .exited), session("q", .question, liveness: .exited),
                          session("d", .done, liveness: .exited), session("live", .done)]), at: secs(1))
        #expect(s.agents.visible.map(\.id) == [id("live")])
    }

    @Test func untrackedSessionsGoQuietAfterSilence() {
        var s = launched()
        s.reduce(.agents([session("u", .working, liveness: .untracked)]), at: secs(1))
        #expect(s.nextDeadline == secs(1).advanced(by: AgentBoard.silence))
        s.reduce(.tick, at: secs(1).advanced(by: AgentBoard.silence))
        #expect(s.layout == .dormant)
    }

    @Test func theListPutsTheMostUrgentFirst() {
        var s = launched()
        s.reduce(.agents([session("w", .working, since: 5), session("d", .done, since: 4), session("f", .failed, since: 3),
                          session("q", .question, since: 2), session("p", .permission, since: 6, at: 6)]), at: secs(6))
        #expect(s.agents.visible.map(\.id.session) == ["p", "q", "f", "d", "w"])
        #expect(s.wings == [.agentAttention(s.agents.visible[0], others: 3)])
    }

    @Test func clickingARowSeesItClosesTheNotchAndAsksForFocusOnce() {
        var s = launched()
        s.reduce(.agents([session("a", .done)]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        s.reduce(.agentActivated(id("a")), at: secs(3))
        #expect(!s.surface.isOpen)
        #expect(s.agents.focusRequest == AgentFocusRequest(session: id("a"), host: "com.t3tools.t3code", at: secs(3)))
        #expect(s.agents.visible.isEmpty)
        let before = s
        s.reduce(.tick, at: secs(4))
        #expect(s.agents.focusRequest == before.agents.focusRequest)
    }

    @Test func theListIsSplitIntoSectionsAndEmptyOnesAreLeftOut() {
        var s = launched()
        s.reduce(.agents([session("w", .working), session("d", .done), session("f", .failed), session("q", .question)]), at: secs(2))
        #expect(s.agents.groups.map(\.kind) == [.needsYou, .working, .completed])
        #expect(s.agents.groups.map { $0.sessions.count } == [1, 1, 2])
        s.reduce(.agents([session("w", .working)]), at: secs(3))
        #expect(s.agents.groups.map(\.kind) == [.working])
    }

    @Test func theAgentsPageFitsItsListAndDoesNotShrinkUnderThePointer() {
        let finished = ["a", "b", "c", "d"].map { session($0, .done) }
        var s = launched()
        s.reduce(.agents([session("a", .working)]), at: secs(2))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        #expect(s.page == .agents)
        #expect(s.activeRect == geometry.activeRect(for: .expanded))
        s.reduce(.agents(finished), at: secs(3))
        let full = s.activeRect
        #expect(full.height > geometry.activeRect(for: .expanded).height && geometry.canvas.contains(full))
        s.reduce(.agentDismissed(id("a")), at: secs(4))
        #expect(s.activeRect == full)
        s.reduce(.pointerDown(farAway), at: secs(5))
        s.reduce(.pointerDown(onNotch), at: secs(6))
        #expect(s.activeRect.height < full.height)
    }

    @Test func aLongListScrollsInsideTheCanvas() {
        var s = launched()
        s.reduce(.agents((0..<20).map { session("s\($0)", .working) }), at: secs(2))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        #expect(geometry.canvas.contains(s.activeRect))
    }

    @Test func showPageIsIgnoredWhileClosed() {
        var s = launched()
        s.reduce(.showPage(.agents), at: t0)
        #expect(s.page == .timer)
    }

    @Test(arguments: [
        (Timer.idle, Agents.none, [] as [Expected]),
        (.idle, .working, [.agentsBusy]),
        (.idle, .attention, [.agentAttention]),
        (.running, .none, [.timer]),
        (.running, .working, [.timer, .agentsBusy]),
        (.running, .attention, [.agentAttention, .timer]),
        (.paused, .working, [.timer, .agentsBusy]),
        (.doneUnseen, .none, [.timerDone]),
        (.doneUnseen, .attention, [.timerDone, .agentAttention]),
        (.doneSeen, .working, [.agentsBusy]),
        (.doneSeen, .attention, [.agentAttention]),
    ])
    func wingsShowTimerAndAgents(timer: Timer, agents: Agents, expected: [Expected]) {
        var s = launched()
        let minute = TimerDuration(seconds: 60)!, hour = TimerDuration(seconds: 3600)!
        switch timer {
        case .idle: break
        case .running: s.reduce(.run(hour, .focus), at: t0)
        case .paused:
            s.reduce(.run(hour, .focus), at: t0)
            s.reduce(.timer(.pause), at: secs(1))
        case .doneUnseen:
            s.reduce(.run(minute, .focus), at: t0)
            s.reduce(.tick, at: secs(60))
        case .doneSeen:
            s.reduce(.run(minute, .focus), at: t0)
            s.reduce(.tick, at: secs(60))
            s.reduce(.pointerDown(onNotch), at: secs(61))
            s.reduce(.pointerDown(farAway), at: secs(62))
        }
        switch agents {
        case .none: break
        case .working: s.reduce(.agents([session("w", .working, since: 63, at: 63)]), at: secs(63))
        case .attention: s.reduce(.agents([session("q", .question, since: 63, at: 63)]), at: secs(63))
        }
        #expect(s.wings.map(Expected.init) == expected)
    }

    enum Timer: CaseIterable, Sendable { case idle, running, paused, doneUnseen, doneSeen }
    enum Agents: CaseIterable, Sendable { case none, working, attention }
    enum Expected: Sendable {
        case timerDone, agentAttention, timer, music, agentsBusy
        init(_ w: WingContent) {
            switch w {
            case .timerDone: self = .timerDone
            case .agentAttention: self = .agentAttention
            case .timer: self = .timer
            case .music: self = .music
            case .agentsBusy: self = .agentsBusy
            }
        }
    }
}

/// Payloads trimmed from what each CLI's hooks sent in a real turn (Cursor's from its bundled schema).
@Suite struct SubagentHooks {
    private final class Inbox {
        var records: [String: AgentRecord] = [:]
        private var clock = wall0

        func hook(_ json: String, _ tool: AgentTool = .claude, event: String? = nil) {
            guard let input = HookInput.parse(Data(json.utf8), tool: tool, event: event) else { return }
            clock += 1
            let context = HookContext(tool: tool, pid: 1, pidStart: 1, host: nil)
            for record in HookMapping.writes(input, context: context, wallNow: clock, previous: { records[$0] }) {
                records[record.session] = record
            }
        }
    }

    private func claude(_ name: String, agent: String? = nil, extra: String = "") -> String {
        let id = agent.map { #","agent_id":"\#($0)","agent_type":"general-purpose""# } ?? ""
        return #"{"session_id":"s","cwd":"/r","hook_event_name":"\#(name)"\#(id)\#(extra)}"#
    }

    @Test(arguments: [AgentTool.claude, .codex])
    func aSubagentGetsItsOwnRecordAndLeavesItsParentsStatusAlone(tool: AgentTool) {
        let inbox = Inbox()
        inbox.hook(claude("UserPromptSubmit"), tool)
        inbox.hook(claude("SubagentStart", agent: "a1"), tool)
        inbox.hook(claude("SubagentStart", agent: "a2"), tool)
        #expect(inbox.records["a1"]?.parent == "s" && inbox.records["a1"]?.status == .working)
        inbox.hook(claude("PermissionRequest", agent: "a1", extra: #","tool_name":"Bash","tool_input":{"command":"curl x"}"#), tool)
        #expect(inbox.records["a1"]?.status == .permission && inbox.records["a1"]?.toolDetail == "curl x")
        #expect(inbox.records["a2"]?.status == .working)
        #expect(inbox.records["s"]?.status == .working)
        inbox.hook(claude("PostToolUse", agent: "a1", extra: #","tool_name":"Bash""#), tool)
        #expect(inbox.records["a1"]?.status == .working)
        inbox.hook(claude("SubagentStop", agent: "a1"), tool)
        #expect(inbox.records["a1"]?.status == .done && inbox.records["s"]?.status == .working)
    }

    @Test func aSubagentAtWorkDoesNotAnswerWhatItsParentAsks() {
        let inbox = Inbox()
        inbox.hook(claude("UserPromptSubmit"))
        inbox.hook(claude("SubagentStart", agent: "a1"))
        inbox.hook(claude("PermissionRequest", extra: #","tool_name":"Bash","tool_input":{"command":"rm x"}"#))
        inbox.hook(claude("PostToolUse", agent: "a1", extra: #","tool_name":"Read""#))
        #expect(inbox.records["s"]?.status == .permission && inbox.records["s"]?.toolDetail == "rm x")
        #expect(inbox.records["a1"]?.status == .working)
        inbox.hook(claude("PostToolUse", extra: #","tool_name":"Bash""#))
        #expect(inbox.records["s"]?.status == .working)
    }

    @Test func aStoppedSubagentIsNotReopenedByItsLateToolEvent() {
        let inbox = Inbox()
        inbox.hook(claude("UserPromptSubmit"))
        inbox.hook(claude("SubagentStart", agent: "a1"))
        inbox.hook(claude("Stop"))
        inbox.hook(claude("SubagentStop", agent: "a1"))
        inbox.hook(claude("PostToolUse", agent: "a1", extra: #","tool_name":"SubagentHandback""#))
        #expect(inbox.records["a1"]?.status == .done && inbox.records["s"]?.status == .done)
    }

    @Test func withoutAStartEventASubagentsHooksStillCountForItsParent() {
        let inbox = Inbox()
        inbox.hook(claude("UserPromptSubmit"))
        inbox.hook(claude("PermissionRequest", agent: "a1", extra: #","tool_name":"Bash""#))
        inbox.hook(claude("SubagentStop", agent: "a1"))
        #expect(inbox.records.keys.sorted() == ["s"] && inbox.records["s"]?.status == .permission)
    }

    @Test func aLaunchResultNamesItsSubagent() {
        let inbox = Inbox()
        inbox.hook(claude("SubagentStart", agent: "a1"))
        #expect(inbox.records["a1"]?.name == "general-purpose")
        inbox.hook(claude("PostToolUse", extra: #","tool_name":"Agent","tool_response":{"agentId":"a1","description":"Run the tests"}"#))
        inbox.hook(claude("PreToolUse", agent: "a1", extra: #","tool_name":"Bash""#))
        #expect(inbox.records["a1"]?.name == "Run the tests")
    }

    @Test func antigravitysChildConversationBelongsToItsRoot() {
        let inbox = Inbox()
        func agy(_ event: String, _ conversation: String, extra: String = "") {
            inbox.hook(#"{"conversationId":"\#(conversation)","rootConversationId":"root","cwd":"/a"\#(extra)}"#,
                       .antigravity, event: event)
        }
        agy("PreInvocation", "root")
        agy("PreInvocation", "child")
        agy("PostToolUse", "child", extra: #","toolCall":{"name":"run_command","args":{"CommandLine":"echo one"}}"#)
        #expect(inbox.records["root"]?.parent == nil && inbox.records["root"]?.toolName == nil)
        #expect(inbox.records["child"]?.parent == "root" && inbox.records["child"]?.toolDetail == "echo one")
        agy("Stop", "child")
        #expect(inbox.records["child"]?.status == .done && inbox.records["root"]?.status == .working)
    }

    @Test func cursorsSubagentEventsNameTheirParent() {
        let inbox = Inbox()
        inbox.hook(#"{"conversation_id":"p","hook_event_name":"beforeSubmitPrompt","workspace_roots":["/w"]}"#, .cursor)
        inbox.hook(#"{"conversation_id":"p","hook_event_name":"subagentStart","subagent_id":"c","parent_conversation_id":"p","subagent_type":"shell","task":"Run echo one"}"#, .cursor)
        #expect(inbox.records["c"]?.parent == "p" && inbox.records["c"]?.name == "Run echo one")
        inbox.hook(#"{"conversation_id":"p","hook_event_name":"subagentStop","subagent_id":"c","parent_conversation_id":"p","status":"error"}"#, .cursor)
        #expect(inbox.records["c"]?.status == .failed && inbox.records["p"]?.status == .working)
    }

    @Test func aRecordWrittenBeforeSubagentsStillReads() throws {
        let old = #"{"v":1,"tool":"claude","session":"s","status":"working","since":1,"updated":1,"ended":false}"#
        let record = try JSONDecoder().decode(AgentRecord.self, from: Data(old.utf8))
        #expect(record.parent == nil && record.name == nil)
    }
}

@Suite final class Places {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("places-\(UUID().uuidString)", isDirectory: true)

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func folder(_ path: String) throws -> String {
        let folder = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.path
    }

    private func write(_ text: String, to path: String) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }

    @Test func aFolderInARepositoryIsNamedByItAndItsBranch() throws {
        let deep = try folder("Shop/Sources/Cart")
        try folder("Shop/.git")
        try write("ref: refs/heads/feat/cart\n", to: "Shop/.git/HEAD")
        let place = GitPlace(of: deep)
        #expect(place?.project == "Shop" && place?.branch == "feat/cart")
    }

    @Test func aWorktreeIsNamedByItsRepository() throws {
        let deep = try folder("Shop/.worktrees/cart/Sources")
        try folder("Shop/.git/worktrees/cart")
        try write("ref: refs/heads/feat/cart\n", to: "Shop/.git/worktrees/cart/HEAD")
        try write("gitdir: ../../.git/worktrees/cart\n", to: "Shop/.worktrees/cart/.git")
        let place = GitPlace(of: deep)
        #expect(place?.project == "Shop" && place?.branch == "feat/cart")
    }

    @Test func aDetachedHeadHasNoBranch() throws {
        let shop = try folder("Shop")
        try folder("Shop/.git")
        try write("a41d1c6f8be053d6b1c3981d3605c1a63b0836c4\n", to: "Shop/.git/HEAD")
        let place = GitPlace(of: shop)
        #expect(place?.project == "Shop" && place?.branch == nil)
    }

    @Test func aFolderOutsideARepositoryIsNoPlace() throws {
        #expect(GitPlace(of: try folder("Notes")) == nil)
    }

    @Test func onlyTheStartOfAHugeHeadIsRead() throws {
        let shop = try folder("Shop")
        try folder("Shop/.git")
        try write("ref: refs/heads/main", to: "Shop/.git/HEAD")
        // a sparse file, so it takes no disk
        let head = try FileHandle(forWritingTo: root.appendingPathComponent("Shop/.git/HEAD"))
        try head.truncate(atOffset: 50_000_000)
        try head.close()
        #expect(try #require(GitPlace(of: shop)?.branch).utf8.count <= 4096)
    }

    @Test func aRecordsRepositoryNamesItsSession() {
        var record = AgentRecord(tool: .claude, session: "s", cwd: "/src/Shop/Sources", status: .working, toolName: nil,
                                 since: wall0, updated: wall0, ended: false, pid: 1, pidStart: 1, host: nil)
        #expect(AgentSession(record: record, liveness: .alive, wallNow: wall0, now: t0).project == "Sources")
        record.project = "Shop"
        record.branch = "main"
        let session = AgentSession(record: record, liveness: .alive, wallNow: wall0, now: t0)
        #expect(session.project == "Shop" && session.branch == "main")
    }
}

@Suite struct SubagentsInTheNotch {
    private func child(_ name: String, _ status: AgentStatus, of parent: String = "p", since: Double = 1,
                       detail: String? = "npm test") -> AgentSession {
        let record = AgentRecord(tool: .claude, session: name, cwd: "/r", status: status, toolName: "Bash",
                                 since: wall0 + since, updated: wall0 + since, ended: false, pid: 1, pidStart: 1,
                                 host: "com.apple.Terminal", toolDetail: detail, parent: parent)
        return AgentSession(record: record, liveness: .alive, wallNow: wall0 + since, now: secs(since))
    }

    private func entry(_ s: NotchState) -> AgentEntry? { s.agents.groups.first?.entries.first }

    @Test func subagentsFoldUnderTheirSessionAndCountOnce() {
        var s = launched()
        s.reduce(.agents([session("p", .working), child("a", .working), child("b", .done)]), at: secs(1))
        #expect(s.wings == [.agentsBusy(count: 1)])
        #expect(s.agents.visible.map(\.id) == [id("p")])
        #expect(entry(s)?.subagents.map(\.id) == [id("a"), id("b")])
        #expect(entry(s)?.working == 1 && entry(s)?.shown.isEmpty == true && entry(s)?.asks == false)
        s.reduce(.agentSubagentsToggled(id("p")), at: secs(2))
        #expect(entry(s)?.shown.count == 2)
        s.reduce(.agentSubagentsToggled(id("p")), at: secs(3))
        #expect(entry(s)?.shown.isEmpty == true)
    }

    @Test func aSubagentThatNeedsTheUserShowsWhileCollapsed() {
        var s = launched()
        s.reduce(.agents([session("p", .working), child("a", .permission), child("b", .working)]), at: secs(1))
        #expect(s.agents.groups.map(\.kind) == [.needsYou])
        #expect(entry(s)?.shown.map(\.id) == [id("a")] && entry(s)?.asks == true)
        #expect(s.wings == [.agentAttention(s.agents.attention[0], others: 0)])
        #expect(s.agents.attention.map(\.id) == [id("a")])
        s.reduce(.agentDismissed(id("a")), at: secs(2))
        #expect(entry(s)?.shown.map(\.id) == [id("a")])
        #expect(s.wings == [.agentsBusy(count: 1)] && s.agents.tone == .permission)
    }

    @Test func thePermissionEchoOnTheParentIsNotCountedTwice() {
        var s = launched()
        s.reduce(.agents([session("p", .permission), child("a", .permission)]), at: secs(1))
        #expect(s.agents.attention.map(\.id) == [id("a")])
        #expect(entry(s)?.session.status == .working)
    }

    @Test func aFinishedSubagentCallsForNothing() {
        var s = launched()
        s.reduce(.agents([session("p", .working), child("a", .done), child("b", .failed)]), at: secs(1))
        #expect(s.agents.attention.isEmpty && s.agents.toReview.isEmpty)
    }

    @Test func aBackgroundSubagentKeepsItsSessionWorkingUntilItFinishes() {
        var s = launched()
        s.reduce(.agents([session("p", .done, since: 10, at: 10), child("a", .done, since: 8),
                          child("b", .working, since: 5)]), at: secs(10))
        #expect(s.agents.groups.map(\.kind) == [.working])
        #expect(entry(s)?.session.status == .working && entry(s)?.session.since == secs(5))
        #expect(entry(s)?.working == 1)
        #expect(s.wings == [.agentsBusy(count: 1)])
        #expect(s.agents.attention.isEmpty && s.agents.toReview.isEmpty)

        // Clear on Completed and clicking the row leave a waiting parent at work.
        s.reduce(.agentsFinishedCleared, at: secs(11))
        s.reduce(.agentActivated(id("p")), at: secs(12))
        #expect(s.agents.visible.map(\.id) == [id("p")])

        // When the last subagent finishes, the session completes at that subagent's finish time.
        s.reduce(.agents([session("p", .done, since: 10, at: 20), child("a", .done, since: 8),
                          child("b", .done, since: 20)]), at: secs(20))
        #expect(s.agents.groups.map(\.kind) == [.completed])
        #expect(entry(s)?.session.status == .done && entry(s)?.session.since == secs(20))
        #expect(s.agents.attention.map(\.id) == [id("p")])
    }

    @Test func aBackgroundSubagentAskingAfterTheParentStoppedCountsOnce() {
        var s = launched()
        s.reduce(.agents([session("p", .done, since: 10, at: 15), child("a", .permission, since: 15)]), at: secs(15))
        #expect(s.agents.groups.map(\.kind) == [.needsYou])
        #expect(entry(s)?.session.status == .working)
        #expect(s.agents.attention.map(\.id) == [id("a")] && s.agents.toReview.map(\.id) == [id("a")])
        s.reduce(.agentDismissed(id("a")), at: secs(16))
        #expect(s.wings == [.agentsBusy(count: 1)] && s.agents.tone == .permission)
    }

    @Test func aBackgroundSubagentRunningAcrossLaunchStillPulsesWhenItFinishes() {
        var s = NotchState(geometry: geometry, now: secs(50))
        s.reduce(.agents([session("p", .done, since: 10, at: 50), child("a", .working, since: 5)]), at: secs(50))
        #expect(s.agents.groups.map(\.kind) == [.working])
        s.reduce(.agents([session("p", .done, since: 10, at: 60), child("a", .done, since: 60)]), at: secs(60))
        #expect(s.agents.groups.map(\.kind) == [.completed])
        #expect(s.agents.attention.map(\.id) == [id("p")])
    }

    @Test func clearingASessionTakesItsFinishedSubagentsAndNewWorkBringsItBack() {
        var s = launched()
        s.reduce(.agents([session("p", .done), child("a", .done)]), at: secs(1))
        s.reduce(.agentsFinishedCleared, at: secs(2))
        #expect(s.agents.visible.isEmpty)
        s.reduce(.agents([session("p", .done), child("a", .done), child("b", .working, since: 3)]), at: secs(3))
        #expect(s.agents.groups.map(\.kind) == [.working])
        #expect(entry(s)?.subagents.map(\.id) == [id("b")])
        s.reduce(.agents([session("p", .done), child("a", .done), child("b", .permission, since: 4)]), at: secs(4))
        #expect(s.agents.visible.map(\.id) == [id("p")])
        #expect(entry(s)?.subagents.map(\.id) == [id("b")])
    }

    @Test func clickingTheSessionAnswersForItsSubagents() {
        var s = launched()
        s.reduce(.agents([session("p", .working), child("a", .permission)]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        s.reduce(.agentActivated(id("p")), at: secs(3))
        #expect(s.agents.attention.isEmpty)
        #expect(s.agents.focusRequest?.session == id("p"))
    }

    @Test func clickingASubagentBringsItsAppForward() {
        var s = launched()
        s.reduce(.agents([session("p", .working), child("a", .permission)]), at: secs(1))
        s.reduce(.agentActivated(id("a")), at: secs(2))
        #expect(s.agents.focusRequest == AgentFocusRequest(session: id("a"), host: "com.apple.Terminal", at: secs(2)))
    }

    @Test func aFinishedSubagentStaysListedWhenClickedAndAfterARelaunch() {
        var s = launched()
        s.reduce(.agents([session("p", .working), child("a", .done), child("b", .done, since: -60)]), at: secs(1))
        s.reduce(.agentActivated(id("a")), at: secs(2))
        #expect(s.agents.focusRequest?.session == id("a"))
        #expect(entry(s)?.subagents.map(\.id) == [id("a"), id("b")])
    }

    @Test func subagentsLeaveWithTheirSession() {
        var s = launched()
        s.reduce(.agents([child("a", .working), child("b", .permission)]), at: secs(1))
        #expect(s.agents.visible.isEmpty && s.layout == .dormant)
    }

    @Test func thePanelGrowsToFitTheUnfoldedList() {
        var s = launched()
        s.reduce(.agents([session("p", .working), child("a", .working), child("b", .working)]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        let folded = s.activeRect.height
        s.reduce(.agentSubagentsToggled(id("p")), at: secs(3))
        #expect(s.activeRect.height > folded && geometry.canvas.contains(s.activeRect))
    }
}

@Suite struct AgentReplyTests {
    private func replyable(_ name: String, _ status: AgentStatus, token: String? = "tok-1",
                           since: Double = 1, at seen: Double = 1, toolName: String? = "Bash") -> AgentSession {
        let record = AgentRecord(tool: .claude, session: name, cwd: "/Users/me/src/Notched", status: status,
                                 toolName: toolName, since: wall0 + since, updated: wall0 + since, ended: false,
                                 pid: 1, pidStart: 1, host: "com.t3tools.t3code", replyToken: token)
        return AgentSession(record: record, liveness: .alive, wallNow: wall0 + seen, now: secs(seen))
    }

    private func json(_ text: String?) -> [String: Any]? {
        guard let text else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    @Test func wireRoundTripsRegistrationAndDecisions() {
        let reg = AgentReplyWire.Registration(token: "t-1", tool: .claude, session: "s-1", kind: .permission)
        let line = AgentReplyWire.registrationLine(reg)
        #expect(line.last == 0x0A)
        #expect(AgentReplyWire.parseRegistration(Data(line.dropLast())) == reg)

        let decisions: [AgentReplyDecision] = [.allow, .deny(nil), .deny("not now"), .answer(["use v2"]), .passthrough]
        for decision in decisions {
            let encoded = AgentReplyWire.decisionLine(decision)
            #expect(encoded.last == 0x0A)
            #expect(AgentReplyWire.parseDecision(Data(encoded.dropLast())) == decision)
        }
    }

    @Test func replyKindMatchesOnlyBlockingHooks() {
        let claudePerm = Data(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Bash"}"#.utf8)
        let claudeNotif = Data(#"{"session_id":"s1","hook_event_name":"Notification","notification_type":"permission_prompt"}"#.utf8)
        let claudeAsk = Data(#"{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion"}"#.utf8)
        let codexPerm = Data(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Bash"}"#.utf8)

        #expect(AgentReplyWire.replyKind(payload: claudePerm, tool: .claude, event: .permission("Bash")) == .permission)
        #expect(AgentReplyWire.replyKind(payload: claudeNotif, tool: .claude, event: .permission(nil)) == nil)
        #expect(AgentReplyWire.replyKind(payload: claudeAsk, tool: .claude, event: .question("AskUserQuestion")) == .question)
        #expect(AgentReplyWire.replyKind(payload: codexPerm, tool: .codex, event: .permission("Bash")) == .permission)
        #expect(AgentReplyWire.replyKind(payload: claudePerm, tool: .cursor, event: .permission("Bash")) == nil)
    }

    @Test func hookStdoutFormatsPermissionQuestionAndPassthrough() {
        let payload = Data(#"{"hook_event_name":"PreToolUse","tool_name":"ExitPlanMode","tool_input":{"plan":"Use v2"}}"#.utf8)
        #expect(AgentReplyWire.hookStdout(tool: .claude, kind: .permission, decision: .passthrough, payload: payload) == nil)
        #expect(AgentReplyWire.hookStdout(tool: .codex, kind: .permission, decision: .passthrough, payload: payload) == "{}")

        let allow = json(AgentReplyWire.hookStdout(tool: .claude, kind: .permission, decision: .allow, payload: payload))?["hookSpecificOutput"] as? [String: Any]
        #expect(allow?["hookEventName"] as? String == "PermissionRequest")
        #expect((allow?["decision"] as? [String: Any])?["behavior"] as? String == "allow")

        let denyNoMsg = json(AgentReplyWire.hookStdout(tool: .claude, kind: .permission, decision: .deny("   "), payload: payload))?["hookSpecificOutput"] as? [String: Any]
        let denyDecision = denyNoMsg?["decision"] as? [String: Any]
        #expect(denyDecision?["behavior"] as? String == "deny" && denyDecision?["message"] == nil)

        let denyWithMsg = json(AgentReplyWire.hookStdout(tool: .claude, kind: .permission, decision: .deny("use rg"), payload: payload))?["hookSpecificOutput"] as? [String: Any]
        #expect((denyWithMsg?["decision"] as? [String: Any])?["message"] as? String == "use rg")

        let qAllow = json(AgentReplyWire.hookStdout(tool: .claude, kind: .question, decision: .allow, payload: payload))?["hookSpecificOutput"] as? [String: Any]
        #expect(qAllow?["hookEventName"] as? String == "PreToolUse")
        #expect(qAllow?["permissionDecision"] as? String == "allow")
        #expect(qAllow?["updatedInput"] as? [String: String] == ["plan": "Use v2"], "Claude Code ignores an allowed plan without its input")

        let qAnswer = json(AgentReplyWire.hookStdout(tool: .claude, kind: .question, decision: .answer(["option B"]), payload: payload))?["hookSpecificOutput"] as? [String: Any]
        #expect(qAnswer?["permissionDecision"] as? String == "deny")
        #expect(qAnswer?["permissionDecisionReason"] as? String == "The user answered directly: option B")
    }

    @Test func typedTextAnswersWhatTheAgentAsked() {
        #expect(replyable("a", .permission).prompt == .permission)
        #expect(replyable("a", .question, toolName: "ExitPlanMode").prompt == .plan)
        #expect(replyable("a", .question, toolName: "AskUserQuestion").prompt == .question)
        #expect(replyable("a", .permission, token: nil).prompt == nil)

        #expect(AgentPrompt.permission.decision(typed: " ") == .deny(nil))
        #expect(AgentPrompt.permission.decision(typed: "use rg ") == .deny("use rg"))
        #expect(AgentPrompt.plan.decision(typed: " ") == nil)
        #expect(AgentPrompt.plan.decision(typed: "keep v1") == .deny("keep v1"))
        #expect(AgentPrompt.question.decision(typed: "") == nil)
        #expect(AgentPrompt.question.decision(typed: "postgres") == .answer(["postgres"]))
    }

    @Test func composerPreservesDraftAndHandlesSendAndError() {
        var s = launched()
        let item = replyable("a", .question, token: "tok-1", toolName: "AskUserQuestion")
        s.reduce(.agents([item]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        #expect(s.page == .agents && !s.acceptsKeyInput)

        s.reduce(.agentReplyBegin(id("a")), at: secs(3))
        #expect(s.acceptsKeyInput && s.agents.composer?.text == "")

        s.reduce(.agentReplyTextChanged("pick postgres"), at: secs(4))
        s.reduce(.agentReplyCancel, at: secs(5))
        #expect(!s.acceptsKeyInput && s.agents.composer == nil)

        s.reduce(.agentReplyBegin(id("a")), at: secs(6))
        #expect(s.agents.composer?.text == "pick postgres")

        // whitespace-only answers are ignored
        s.reduce(.agentReplySubmit("   "), at: secs(7))
        s.reduce(.agentReplyTextChanged("pick postgres"), at: secs(7))
        #expect(s.agents.replyRequest == nil)

        s.reduce(.agentReplySend(id("a"), .answer(["pick postgres"])), at: secs(8))
        let reqID = s.agents.replyRequest?.id
        #expect(reqID == 1 && s.agents.replyRequest?.decision == .answer(["pick postgres"]))
        #expect(s.agents.isSending(item) && s.agents.composer?.isSending == true)

        // error keeps composer open and clears sending
        s.reduce(.agentReplyResult(1, error: "Prompt already closed"), at: secs(9))
        #expect(!s.agents.isSending(item))
        #expect(s.agents.composer?.isSending == false && s.agents.composer?.error == "Prompt already closed")

        // retry succeeds, clears composer and draft
        s.reduce(.agentReplySend(id("a"), .answer(["pick postgres"])), at: secs(10))
        #expect(s.agents.replyRequest?.id == 2)
        s.reduce(.agentReplyResult(2, error: nil), at: secs(11))
        #expect(s.agents.composer == nil && !s.acceptsKeyInput)

        s.reduce(.agentReplyBegin(id("a")), at: secs(12))
        #expect(s.agents.composer == nil, "an answered question takes no second answer")
    }

    @Test func severalQuestionsAreAnsweredOneByOneAndSentTogether() {
        let asked = [AgentQuestion(text: "Which database?", choices: [.init(label: "Postgres"), .init(label: "SQLite")]),
                     AgentQuestion(text: "Which region?")]
        let record = AgentRecord(tool: .claude, session: "a", cwd: "/r", status: .question, toolName: "AskUserQuestion",
                                 since: wall0 + 1, updated: wall0 + 1, ended: false, pid: 1, pidStart: 1, host: nil,
                                 replyToken: "tok", brief: "Which database?", questions: asked)
        let item = AgentSession(record: record, liveness: .alive, wallNow: wall0 + 1, now: secs(1))
        var s = launched()
        s.reduce(.agents([item]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        #expect(item.summary == "Which database?")
        let closed = s.activeRect.height
        s.reduce(.agentReplyBegin(id("a")), at: secs(3))
        #expect(item.question(at: s.agents.composer) == asked[0])
        #expect(s.activeRect.height >= closed + 2 * AgentListMetrics.choice && geometry.canvas.contains(s.activeRect))

        s.reduce(.agentReplySubmit("Postgres"), at: secs(4))
        #expect(s.agents.replyRequest == nil && item.question(at: s.agents.composer) == asked[1])
        #expect(s.agents.composer?.text == "")
        s.reduce(.agentReplySubmit("eu-west"), at: secs(5))
        #expect(s.agents.replyRequest?.decision == .answer(["Postgres", "eu-west"]))

        // a failed send can be tried again with the same answer
        s.reduce(.agentReplyResult(1, error: "No"), at: secs(6))
        #expect(s.agents.composer?.text == "eu-west")
        s.reduce(.agentReplySubmit("eu-west"), at: secs(7))
        #expect(s.agents.replyRequest?.decision == .answer(["Postgres", "eu-west"]))
    }

    @Test func answersGoBackAsTheQuestionsOwnAnswers() {
        let payload = Data(#"{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which database?"},{"question":"Which region?"}]}}"#.utf8)
        func output(_ answers: [String]) -> [String: Any]? {
            json(AgentReplyWire.hookStdout(tool: .claude, kind: .question, decision: .answer(answers), payload: payload))?["hookSpecificOutput"] as? [String: Any]
        }
        let all = output(["Postgres", "eu-west"]), input = all?["updatedInput"] as? [String: Any]
        #expect(all?["permissionDecision"] as? String == "allow")
        #expect(input?["answers"] as? [String: String] == ["Which database?": "Postgres", "Which region?": "eu-west"])
        #expect((input?["questions"] as? [Any])?.count == 2)
        #expect(output(["Postgres"])?["permissionDecision"] as? String == "deny", "one answer for two questions is told in words")
    }

    @Test func anAnsweredPromptStopsAskingUntilTheNextOne() {
        var s = launched()
        let newer = replyable("b", .permission, token: "tok-b", since: 2, at: 2)
        s.reduce(.agents([newer, replyable("a", .permission, token: "tok-a")]), at: secs(2))
        s.reduce(.pointerDown(onNotch), at: secs(3))
        s.reduce(.agentReplySend(id("b"), .allow), at: secs(4))
        #expect(s.agents.answer(to: newer) == nil, "not before it has arrived")
        s.reduce(.agentReplyResult(1, error: nil), at: secs(5))
        #expect(s.agents.answer(to: newer) == .allowed && s.agents.prompt(of: newer) == nil)
        #expect(s.agents.visible.map(\.id) == [id("b"), id("a")], "rows keep their place under the pointer")
        #expect(s.agents.attention.map(\.id) == [id("a")])

        // the helper drops the token once the agent has the answer
        let delivered = replyable("b", .permission, token: nil, since: 2, at: 6)
        s.reduce(.agents([delivered]), at: secs(6))
        #expect(s.agents.answer(to: delivered) == .allowed && s.agents.attention.isEmpty)

        // or even before Notched hears that the answer arrived
        var early = launched()
        early.reduce(.agents([newer]), at: secs(2))
        early.reduce(.agentReplySend(id("b"), .allow), at: secs(4))
        early.reduce(.agents([delivered]), at: secs(6))
        early.reduce(.agentReplyResult(1, error: nil), at: secs(6))
        #expect(early.agents.answer(to: delivered) == .allowed)

        // a second prompt can follow without the status changing in between
        let next = replyable("b", .permission, token: "tok-c", since: 2, at: 7)
        s.reduce(.agents([next]), at: secs(7))
        #expect(s.agents.prompt(of: next) == .permission && s.agents.attention.map(\.id) == [id("b")])
    }

    @Test func activateAndDismissEmitPassthroughWhenWaiting() {
        var s = launched()
        s.reduce(.agents([replyable("a", .permission, token: "tok-a"), replyable("b", .permission, token: "tok-b")]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))

        s.reduce(.agentDismissed(id("a")), at: secs(3))
        #expect(s.agents.replyRequest == AgentReplyRequest(id: 1, session: id("a"), token: "tok-a", decision: .passthrough))

        s.reduce(.agentActivated(id("b")), at: secs(4))
        #expect(s.agents.replyRequest == AgentReplyRequest(id: 2, session: id("b"), token: "tok-b", decision: .passthrough))
        #expect(!s.surface.isOpen)
    }

    @Test func snapshotChangeClosesStaleComposerAndClearsSending() {
        var s = launched()
        let first = replyable("a", .permission, token: "tok-1")
        s.reduce(.agents([first]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        s.reduce(.agentReplyBegin(id("a")), at: secs(3))
        s.reduce(.agentReplySend(id("a"), .allow), at: secs(4))
        #expect(s.agents.isSending(first))

        let next = replyable("a", .permission, token: "tok-2", since: 5, at: 5)
        s.reduce(.agents([next]), at: secs(5))
        #expect(s.agents.composer == nil && !s.agents.isSending(next))
    }

    @Test func composingHoldsSurfaceOnPointerLeaveButOutsideClickCloses() {
        var s = launched()
        s.reduce(.agents([replyable("a", .question, token: "tok-1")]), at: secs(1))
        s.reduce(.pointerDown(onNotch), at: secs(2))
        let beforeHeight = s.activeRect.height
        s.reduce(.agentReplyBegin(id("a")), at: secs(3))
        #expect(s.acceptsKeyInput && s.activeRect.height > beforeHeight && geometry.canvas.contains(s.activeRect))

        // leaving the notch does not close while composing
        s.reduce(.pointerMoved(farAway, dragging: false), at: secs(4))
        #expect(s.nextDeadline == nil)
        s.reduce(.tick, at: secs(10))
        #expect(s.surface.isOpen && s.acceptsKeyInput)

        // switching pages cancels the composer and re-enables grace close
        s.reduce(.showPage(.timer), at: secs(11))
        #expect(!s.acceptsKeyInput && s.agents.composer == nil && s.nextDeadline != nil)

        // re-open composer before grace expires, then click outside closes immediately
        s.reduce(.pointerMoved(onNotch, dragging: false), at: secs(11.2))
        s.reduce(.showPage(.agents), at: secs(11.2))
        s.reduce(.agentReplyBegin(id("a")), at: secs(12))
        #expect(s.acceptsKeyInput)
        s.reduce(.pointerDown(farAway), at: secs(13))
        #expect(!s.surface.isOpen && !s.acceptsKeyInput && s.agents.composer == nil)
    }
}
