import Foundation
import Synchronization
import Testing
@testable import NotchedCore

/// Checks the Agents page against every order of events in a small T3 Code world, by breadth-first
/// search over the shipped code. Only T3 Code and the process table are modelled; hooks go through
/// `HookInput.parse` and `HookMapping.writes`, a scan through `isGarbage`, `T3Lineage.merged` and
/// `AgentBoard`. `Scripts/verify-lineage.sh` runs all of it; see .claude/skills/verify-agent-lineage.
@Suite struct LineageModel {
    /// The page looked at fresh in every situation of three threads.
    @Test(.enabled(if: isFull), arguments: [false, true])
    func threeThreads(chatSwitchesAgents: Bool) {
        search(World(names: [.chat, .a, .b], chatSwitchesAgents: chatSwitchesAgents, appLags: false))
    }

    /// Two threads, with what the app and the user do in between: reads that lag, clicks, clears.
    @Test(.enabled(if: isFull), arguments: [false, true])
    func theAppAndTheUserInBetween(chatSwitchesAgents: Bool) {
        search(World(names: [.chat, .a], chatSwitchesAgents: chatSwitchesAgents, appLags: true))
    }

    /// Small enough for every `swift test`.
    @Test(arguments: [false, true]) func twoThreads(chatSwitchesAgents: Bool) {
        search(World(names: [.chat, .a], chatSwitchesAgents: chatSwitchesAgents, appLags: false))
    }

    private static let isFull = ProcessInfo.processInfo.environment["NOTCHED_LINEAGE_MODEL"] == "full"

    /// The first violation ends every search.
    private static let isBroken = Atomic(false)

    private func search(_ start: World) {
        // each situation with the step that led to it, so a violation tells its shortest story
        var found: [(world: World, from: Int, step: String)] = [(start, -1, "")]
        var seen: Set<[Int]> = [start.key]
        var next = 0
        while next < found.count, !Self.isBroken.load(ordering: .relaxed) {
            for (step, world) in found[next].world.steps() where seen.insert(world.key).inserted {
                found.append((world, next, step))
                guard let broken = world.violation() else { continue }
                var story: [String] = []
                var at = found.count - 1
                while at > 0 { story.append(found[at].step); at = found[at].from }
                let lines = story.reversed().enumerated().map { "  \($0 + 1). \($1)" }.joined(separator: "\n")
                guard !Self.isBroken.exchange(true, ordering: .relaxed) else { return }
                Issue.record("\(broken)\n\(lines)")
                return
            }
            next += 1
        }
        guard next == found.count else { return }
        print("lineage model: \(found.count) situations: \(start.names.count) threads, chatSwitchesAgents \(start.chatSwitchesAgents), appLags \(start.appLags)")
        #expect(found.count > 200, "the world shrank: a step no longer happens")
    }
}

private let launch = ContinuousClock.now
private let epoch = 1_800_000_000.0

/// chat ── a ── b, all in the Flotion project. `chat` and `a` run Claude Code with hooks; `b` runs an agent
/// without hooks. The chat's second turn runs in the same session, or in another agent's, as when the user
/// switches provider.
private enum Name: Int, CaseIterable {
    case chat, a, b
    var parent: Name? { Name(rawValue: rawValue - 1) }
    var child: Name? { Name(rawValue: rawValue + 1) }
    var turns: Int { self == .chat ? 2 : 1 }
}

private struct World {
    struct Agent: Hashable {
        /// T3 Code's rows: the turns it started, and when the latest one began or ended.
        var turn = 0
        var working = false
        var failed = false
        var since = 0
        /// The agent processes that are there, and what its hooks have reported.
        var running: Set<Int> = []
        var prompted = false
        var stopped = false
        var asked = false
    }

    let names: [Name]
    let chatSwitchesAgents: Bool
    let appLags: Bool
    var clock = 1
    var agents = Dictionary(uniqueKeysWithValues: Name.allCases.map { ($0, Agent()) })
    var files: [AgentSessionID: AgentRecord] = [:]
    /// What the app last read: T3 Code is read off the main thread, so it lags behind the files.
    var read = T3Lineage()
    var board = AgentBoard(launchedAt: launch)

    /// The session a thread's nth turn runs in, and the number of that session.
    private func session(_ name: Name, turn: Int) -> AgentSessionID { Self.ids[name.rawValue][process(turn) - 1] }
    private static let ids = Name.allCases.map { name in
        (1...2).map { AgentSessionID(tool: name == .b ? .codex : .claude, session: "\(name)-\($0)") }
    }
    /// Left out where it would make the largest world too large; the other three have it.
    private var asks: Bool { !(appLags && chatSwitchesAgents) }
    private static let threads = Name.allCases.map { "\($0)" }
    private func process(_ turn: Int) -> Int { chatSwitchesAgents ? max(turn, 1) : 1 }

    // MARK: T3 Code's rows and the process table

    var lineage: T3Lineage {
        T3Lineage(threads: names.compactMap { name in
            let agent = agents[name]!
            guard agent.turn > 0 else { return nil }
            return T3Lineage.Thread(id: Self.threads[name.rawValue], title: "Title \(name)", folder: "/src/Flotion",
                                    parent: name.parent.map { Self.threads[$0.rawValue] },
                                    sessions: Array(Self.ids[name.rawValue].prefix(process(agent.turn))),
                                    status: agent.working ? .working : agent.failed ? .failed : .done,
                                    since: epoch + Double(agent.since))
        })
    }

    private func owner(of id: AgentSessionID) -> (name: Name, turn: Int)? {
        for name in names {
            if let i = sessions(of: name).firstIndex(of: id) { return (name, i + 1) }
        }
        return nil
    }

    private func liveness(_ id: AgentSessionID) -> Liveness {
        owner(of: id).map { agents[$0.name]!.running.contains($0.turn) } == true ? .alive : .exited
    }

    // MARK: Steps

    func steps() -> [(String, World)] {
        var steps: [(String, World)] = []
        func step(_ what: String, _ change: (inout World) -> Void) {
            var world = self
            world.clock += 1
            change(&world)
            steps.append((what, world))
        }
        for name in names {
            let agent = agents[name]!
            let hooked = name != .b
            let id = session(name, turn: agent.turn)
            let process = process(agent.turn)
            let mayStart = agent.turn < name.turns && !agent.working
                && (name.parent.map { agents[$0]!.working && agents[$0]!.prompted && !agents[$0]!.stopped } ?? true)
            if mayStart {
                step("T3 Code starts turn \(agent.turn + 1) of \(name)") {
                    $0.agents[name]!.turn += 1
                    $0.agents[name]!.working = true
                    $0.agents[name]!.failed = false
                    $0.agents[name]!.since = $0.clock
                    $0.agents[name]!.prompted = false
                    $0.agents[name]!.stopped = false
                }
            }
            if agent.working, !agent.running.contains(process), !agent.prompted {
                step("the agent of \(name) starts") {
                    $0.agents[name]!.running.insert(process)
                    // an agent without hooks is at work from here on
                    if !hooked { $0.agents[name]!.prompted = true }
                }
            }
            if agent.working, agent.running.contains(process), !agent.stopped {
                if hooked, !agent.prompted {
                    step("\(name) reports its prompt") {
                        $0.agents[name]!.prompted = true
                        $0.hook(id, "UserPromptSubmit", cwd: "/src/Flotion")
                    }
                }
                if hooked, agent.prompted, !agent.asked, asks {
                    step("\(name) moves to another folder and asks for permission") {
                        $0.agents[name]!.asked = true
                        $0.hook(id, "PermissionRequest", cwd: "/src/Flotion/Packages/FlotionKit", tool: "Bash")
                    }
                }
                if files[id]?.status == .permission {
                    step("the user allows it in \(name)") { $0.hook(id, "PostToolUse", cwd: "/src/Flotion/Packages/FlotionKit", tool: "Bash") }
                }
                if agent.prompted {
                    step("\(name) ends its turn") {
                        $0.agents[name]!.stopped = true
                        if hooked { $0.hook(id, "Stop", cwd: "/src/Flotion") }
                    }
                }
            }
            if agent.working, agent.stopped {
                step("T3 Code files the end of \(name)") {
                    $0.agents[name]!.working = false
                    $0.agents[name]!.since = $0.clock
                }
            }
            if agent.working, agent.prompted, !agent.running.contains(process) {
                step("T3 Code notices that \(name) crashed") {
                    $0.agents[name]!.working = false
                    $0.agents[name]!.failed = true
                    $0.agents[name]!.since = $0.clock
                }
            }
            for process in agent.running {
                step("agent \(process) of \(name) exits") { $0.agents[name]!.running.remove(process) }
            }
        }
        guard appLags else { return steps }
        step("the app reads T3 Code") { $0.read = $0.lineage }
        step("the app scans the inbox") { $0.scan() }
        step("the app scans the inbox, and the user clicks the row") {
            $0.scan()
            if let row = $0.board.visible.first { $0.board.activate(row.id, at: launch) }
        }
        step("the app scans the inbox, and the user clears the completed turns") {
            $0.scan()
            $0.board.clearFinished()
        }
        return steps
    }

    private mutating func hook(_ id: AgentSessionID, _ event: String, cwd: String, tool: String? = nil) {
        var json = ["session_id": id.session, "hook_event_name": event, "cwd": cwd]
        json["tool_name"] = tool
        let input = HookInput.parse(try! JSONEncoder().encode(json), tool: id.tool)!
        let context = HookContext(tool: id.tool, pid: 1, pidStart: 1, host: T3Lineage.host)
        for record in HookMapping.writes(input, context: context, wallNow: epoch + Double(clock),
                                         previous: { files[AgentSessionID(tool: id.tool, session: $0)] }) {
            files[AgentSessionID(tool: record.tool, session: record.session)] = record
        }
    }

    /// `AgentInbox.scan`, with the files and the process table of this world.
    private mutating func scan() {
        let now = launch.advanced(by: .seconds(clock))
        files = files.filter { !$1.isGarbage(liveness: liveness($0), wallNow: epoch + Double(clock)) }
        // a folder lists its files in any order: the worst is an old agent's after its successor's
        let heard = files.values.sorted { $0.session > $1.session }.map {
            AgentSession(record: $0, liveness: .alive, wallNow: epoch + Double(clock), now: now)
        }
        board.replace(with: read.merged(into: heard, wallNow: epoch + Double(clock), now: now))
    }

    // MARK: Properties, stated from the world and never from the merge

    /// What is wrong on the page, if anything, once the app has caught up with this world.
    func violation() -> String? {
        var world = self
        world.read = world.lineage
        world.scan()
        let shown = world.board
        let known = names.filter { agents[$0]!.turn > 0 }
        func isAtWork(_ name: Name) -> Bool {
            // the end of a turn T3 Code has not filed yet is only known from the hook's file
            let reported = world.files[session(name, turn: agents[name]!.turn)] != nil
            return agents[name]!.working && !(agents[name]!.stopped && reported)
        }
        let atWork = known.contains(where: isAtWork)
        let chat = agents[.chat]!
        let chatIsThere = world.files[session(.chat, turn: chat.turn)] != nil

        // each session the app holds for the chat, cleared or not
        let tops = shown.sessions.filter { $0.parent == nil }
        if tops.count > 1 { return "one chat has \(tops.count) rows: \(tops.map(\.id.session))" }
        if let top = tops.first, owner(of: top.id)?.name != .chat { return "\(top.id.session) is listed as a chat of its own" }
        if atWork, shown.visible.isEmpty { return "an agent is at work and nothing is listed" }
        if chatIsThere, tops.isEmpty { return "the chat's agent is there and the chat is not listed" }
        if !atWork, !chatIsThere, !tops.isEmpty, !chat.working { return "a chat that is over is still listed" }
        guard let top = tops.first else { return nil }

        if top.project != "Flotion" { return "the chat is called \(top.project)" }
        let under = shown.sessions.filter { $0.parent != nil }
        if under.contains(where: { $0.parent != top.id }) { return "an agent is listed under something that is not its chat" }
        let expected = known.filter { $0 != .chat }.map { "Title \($0)" }
        let titles = under.compactMap(\.name).sorted()
        if titles != expected { return "T3 Code lists \(expected) under the chat and Notched lists \(titles)" }
        // cleared rows are left out here, so clearing or clicking must not take an agent off the list
        let entries = shown.groups.flatMap(\.entries)
        if let entry = entries.first, entry.subagents.count != expected.count { return "clearing the chat took its agents off the list" }

        let asking = known.filter { world.files[session($0, turn: agents[$0]!.turn)]?.status == .permission }
        let kind = shown.groups.first?.kind
        if !asking.isEmpty { return kind == .needsYou ? nil : "\(asking.map { "\($0)" }) waits for the user and the page says \(kind as Any)" }
        if atWork, !chat.failed, kind != .working { return "an agent is at work and the page says \(kind as Any)" }
        for name in known where name != .chat {
            let row = under.first { $0.name == "Title \(name)" }
            if isAtWork(name) != (row?.status == .working) { return "\(name) reads \(row?.status as Any)" }
        }
        return nil
    }

    // MARK: Identity

    /// The world with its times replaced by their order, which is all the page compares. Without this
    /// the same situation reached later would count as new, and the search would never end. What the page
    /// showed last is left out: every scan replaces it, and a click follows its scan.
    var key: [Int] {
        // only a mark is compared with another thread's times, so without the user each thread orders its own
        let threads = names.map { times(of: $0) }
        let all = appLags ? Array(Set(threads.joined()).sorted()) : []
        var key: [Int] = []
        for (name, own) in zip(names, threads) {
            let order = appLags ? all : Set(own).sorted()
            func rank(_ time: Double) -> Int { order.firstIndex(of: time)! }
            let agent = agents[name]!
            key += [agent.turn, rank(epoch + Double(agent.since)), agent.running.reduce(0) { $0 | 1 << $1 }]
            key.append([agent.working, agent.failed, agent.prompted, agent.stopped, agent.asked].reduce(0) { $0 * 2 + ($1 ? 1 : 0) })
            for id in sessions(of: name) {
                if let file = files[id] {
                    key += [code(file.status), rank(file.since), rank(file.updated), file.cwd == "/src/Flotion" ? 0 : 1]
                } else {
                    key.append(-1)
                }
                if let mark = board.marks[id] {
                    key += [code(mark.status), rank(mark.stamp), mark.notice == .seen ? 0 : 1]
                } else {
                    key.append(-1)
                }
            }
            if let thread = read.threads.first(where: { $0.id == Self.threads[name.rawValue] }) {
                key += [code(thread.status), thread.sessions.count, rank(thread.since)]
            } else {
                key.append(-1)
            }
        }
        return key
    }

    private func sessions(of name: Name) -> [AgentSessionID] {
        Array(Self.ids[name.rawValue].prefix(process(name.turns)))
    }

    private func times(of name: Name) -> [Double] {
        var times = [epoch + Double(agents[name]!.since)]
        for id in sessions(of: name) {
            if let file = files[id] { times += [file.since, file.updated] }
            if let mark = board.marks[id] { times.append(mark.stamp) }
        }
        for thread in read.threads where thread.id == Self.threads[name.rawValue] { times.append(thread.since) }
        return times
    }

    private func code(_ status: AgentStatus) -> Int {
        switch status {
        case .working: 0
        case .permission: 1
        case .question: 2
        case .done: 3
        case .failed: 4
        }
    }
}
