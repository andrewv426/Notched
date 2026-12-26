import CoreGraphics
import Foundation
import SQLite3
import Testing
@testable import NotchedCore

private let t0 = ContinuousClock.now
private let wall = 1_800_000_000.0

private func claude(_ session: String) -> AgentSessionID { AgentSessionID(tool: .claude, session: session) }

private func heard(_ session: String, _ status: AgentStatus, cwd: String = "/src/Flotion", since: Double = 0,
                   parent: String? = nil, tool: AgentTool = .claude) -> AgentSession {
    let record = AgentRecord(tool: tool, session: session, cwd: cwd, status: status, toolName: nil, since: wall + since,
                             updated: wall + since, ended: false, pid: 1, pidStart: 1, host: T3Lineage.host, parent: parent)
    return AgentSession(record: record, liveness: .alive, wallNow: wall + 60, now: t0)
}

private func thread(_ id: String, _ title: String, under parent: String? = nil, _ status: AgentStatus = .done,
                    sessions: [AgentSessionID]? = nil, since: Double = 0) -> T3Lineage.Thread {
    T3Lineage.Thread(id: id, title: title, folder: "/src/Flotion", parent: parent,
                     sessions: sessions ?? [claude("s-\(id)")], status: status, since: wall + since)
}

private func rows(_ lineage: T3Lineage, _ sessions: [AgentSession]) -> [AgentEntry] {
    var board = AgentBoard(launchedAt: t0.advanced(by: .seconds(-3600)))
    board.replace(with: lineage.merged(into: sessions, wallNow: wall + 60, now: t0))
    return board.groups.flatMap(\.entries)
}

@Suite struct T3LineageInTheNotch {
    /// The report: a chat at work whose shell had moved into a package, and six agents that had all finished.
    @Test func aChatKeepsItsNameAndListsTheAgentsThatFinished() {
        let titles = ["Add Venn diagrams", "Add timelines", "Closing round", "Last round", "Arrows, restarted", "Arrows"]
        let lineage = T3Lineage(threads: [thread("chat", "Project PR review", .working)]
            + titles.enumerated().map { thread("a\($0)", $1, under: "chat", since: -Double($0)) })
        let listed = rows(lineage, [heard("s-chat", .working, cwd: "/src/Flotion/.worktrees/flow-all/Packages/FlotionKit")])
        #expect(listed.map(\.session.project) == ["Flotion"])
        #expect(listed.first?.subagents.map(\.name) == titles)
        #expect(listed.first?.working == 0)
    }

    @Test func aStoppedChatIsListedWhileItsAgentsWork() {
        let lineage = T3Lineage(threads: [thread("chat", "Chat"), thread("a", "Agent", under: "chat", .working)])
        let listed = rows(lineage, [])
        #expect(listed.map(\.id) == [claude("s-chat")] && listed.first?.session.status == .working)
        #expect(listed.first?.subagents.map(\.name) == ["Agent"])
        #expect(rows(T3Lineage(threads: [thread("chat", "Chat"), thread("a", "Agent", under: "chat")]), []).isEmpty)
    }

    @Test func aLiveAgentsHooksSpeakForItsThread() {
        let lineage = T3Lineage(threads: [thread("chat", "Chat", .working), thread("a", "Agent", under: "chat", .working)])
        let asking = rows(lineage, [heard("s-chat", .working), heard("s-a", .permission)])
        #expect(asking.count == 1 && asking.first?.shown.map(\.name) == ["Agent"])
    }

    @Test func aDelegatedAgentsOwnSubagentGoesUnderTheChat() {
        let lineage = T3Lineage(threads: [thread("chat", "Chat", .working), thread("a", "Agent", under: "chat", .working)])
        let listed = rows(lineage, [heard("s-chat", .working), heard("s-a", .working), heard("sub", .working, parent: "s-a")])
        #expect(listed.count == 1 && Set(listed[0].subagents.map(\.id.session)) == ["s-a", "sub"])
    }

    @Test func aChatThatChangedAgentsIsOneRow() {
        let codex = AgentSessionID(tool: .codex, session: "old")
        let lineage = T3Lineage(threads: [thread("chat", "Chat", .working, sessions: [codex, claude("new")])])
        let listed = rows(lineage, [heard("old", .done, tool: .codex), heard("new", .working, since: 5)])
        #expect(listed.map(\.id) == [claude("new")])
    }

    @Test func clearingAChatKeepsItsAgentsForTheNextTurn() {
        let lineage = T3Lineage(threads: [thread("chat", "Chat"), thread("a", "Agent", under: "chat")])
        var board = AgentBoard(launchedAt: t0.advanced(by: .seconds(-3600)))
        func hear(_ status: AgentStatus, at since: Double) {
            board.replace(with: lineage.merged(into: [heard("s-chat", status, since: since)], wallNow: wall + 60, now: t0))
        }
        hear(.done, at: 1)
        board.clearFinished()
        #expect(board.visible.isEmpty)
        hear(.working, at: 2)
        #expect(board.groups.first?.entries.first?.subagents.map(\.name) == ["Agent"])
    }

    @Test func sessionsOutsideT3CodeAreLeftAlone() {
        let sessions = [heard("terminal", .working, cwd: "/src/Notched"), heard("sub", .working, parent: "terminal")]
        #expect(T3Lineage(threads: [thread("chat", "Chat")]).merged(into: sessions, wallNow: wall + 60, now: t0) == sessions)
    }
}

/// A database with the columns `T3Store` reads, in the shapes T3 Code 0.1.18 writes.
private final class T3Fixture {
    let store: T3Store
    private var db: OpaquePointer?
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("t3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = T3Store(database: folder.appendingPathComponent("statev2.sqlite"))
        #expect(sqlite3_open(store.database.path, &db) == SQLITE_OK)
        run("""
            PRAGMA journal_mode = WAL;
            CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT);
            CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT,
              created_at TEXT, updated_at TEXT, deleted_at TEXT);
            CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER,
              status TEXT, requested_at TEXT, completed_at TEXT);
            CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT,
              driver TEXT, updated_at TEXT, payload_json TEXT);
            CREATE TABLE orchestration_v2_projection_subagents (subagent_id TEXT PRIMARY KEY, thread_id TEXT, driver TEXT,
              provider_thread_id TEXT, child_thread_id TEXT, origin TEXT, status TEXT, started_at TEXT, completed_at TEXT,
              payload_json TEXT);
            INSERT INTO projection_projects VALUES ('p', '/src/Flotion');
            """)
    }

    deinit {
        sqlite3_close(db)
        try? FileManager.default.removeItem(at: folder)
    }

    func run(_ sql: String) {
        var error: UnsafeMutablePointer<CChar>?
        #expect(sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK, "\(error.map { String(cString: $0) } ?? "")")
    }

    static func time(_ s: Int) -> String { String(format: "2027-01-15T08:%02d:%02d.500Z", s / 60, s % 60) }
    static func wall(_ s: Int) -> Double { 1_800_000_000 + Double(s) + 0.5 }

    func thread(_ id: String, at s: Int = 0) {
        run("INSERT INTO orchestration_v2_projection_threads VALUES ('\(id)','p','T \(id)','\(Self.time(s))','\(Self.time(s))',NULL)")
    }

    func session(_ id: String, thread: String, driver: String = "claudeAgent", at s: Int = 0) {
        run("""
            INSERT INTO orchestration_v2_projection_provider_threads VALUES ('pt-\(id)','\(thread)','\(driver)','\(Self.time(s))',
            '{"nativeThreadRef":{"nativeId":"\(id)"}}')
            """)
    }

    func turn(_ thread: String, _ ordinal: Int, _ status: String, from: Int, to: Int?) {
        let end = to.map { "'\(Self.time($0))'" } ?? "NULL"
        run("INSERT INTO orchestration_v2_projection_runs VALUES ('\(thread)-\(ordinal)','\(thread)',\(ordinal),'\(status)','\(Self.time(from))',\(end))")
    }

    func delegated(_ child: String, by parent: String, _ status: String, from: Int, to: Int?, origin: String = "app_owned",
                   driver: String = "claudeAgent", native: String? = nil) {
        let end = to.map { "'\(Self.time($0))'" } ?? "NULL"
        run("""
            INSERT INTO orchestration_v2_projection_subagents VALUES ('sub-\(child)-\(from)','\(parent)','\(driver)',NULL,'\(child)',
            '\(origin)','\(status)','\(Self.time(from))',\(end),'{"nativeTaskRef":{"nativeId":"\(native ?? "call")"}}')
            """)
    }
}

@Suite struct T3StoreReading {
    @Test func aChatsSessionFindsItsWholeFamily() throws {
        let t3 = try T3Fixture()
        for id in ["chat", "a", "b", "native", "agy-native", "other"] { t3.thread(id) }
        t3.session("old", thread: "chat", driver: "codex", at: 1)
        t3.session("new", thread: "chat", at: 2)
        t3.session("s-a", thread: "a")
        t3.session("s-b", thread: "b", driver: "antigravity")
        t3.turn("chat", 1, "completed", from: 1, to: 2)
        t3.turn("chat", 2, "running", from: 3, to: nil)
        t3.turn("a", 1, "completed", from: 4, to: 9)
        t3.delegated("a", by: "chat", "completed", from: 4, to: 9)
        t3.delegated("b", by: "a", "failed", from: 5, to: 6, driver: "antigravity")
        t3.delegated("native", by: "chat", "completed", from: 5, to: 7, origin: "provider_native", native: "agent-1")
        t3.delegated("agy-native", by: "chat", "idle", from: 5, to: 7, origin: "provider_native", driver: "antigravity")

        let found = try #require(t3.store.lineage(of: [claude("new")]))
        let byID = Dictionary(uniqueKeysWithValues: found.threads.map { ($0.id, $0) })
        #expect(Set(byID.keys) == ["chat", "a", "b", "native"])
        let folder = "/src/Flotion"
        #expect(byID["chat"] == .init(id: "chat", title: "T chat", folder: folder, parent: nil,
                                      sessions: [AgentSessionID(tool: .codex, session: "old"), claude("new")],
                                      status: .working, since: T3Fixture.wall(3)))
        #expect(byID["a"] == .init(id: "a", title: "T a", folder: folder, parent: "chat", sessions: [claude("s-a")],
                                   status: .done, since: T3Fixture.wall(9)))
        #expect(byID["b"] == .init(id: "b", title: "T b", folder: folder, parent: "a",
                                   sessions: [AgentSessionID(tool: .antigravity, session: "s-b")],
                                   status: .failed, since: T3Fixture.wall(6)))
        #expect(byID["native"]?.sessions == [claude("agent-1")])
        #expect(t3.store.lineage(of: [claude("s-b")]).map { Set($0.threads.map(\.id)) } == Set(byID.keys))
        #expect(t3.store.lineage(of: [claude("unknown")]) == T3Lineage())
    }

    @Test func anAgentAtWorkBringsItsChatWithoutAnySession() throws {
        let t3 = try T3Fixture()
        t3.thread("chat"); t3.thread("a")
        t3.turn("chat", 1, "completed", from: 1, to: 2)
        t3.delegated("a", by: "chat", "running", from: 2, to: nil)
        #expect(t3.store.lineage(of: [])?.threads.map(\.status) == [.done, .working])
    }

    @Test func anAgentSentMoreWorkIsAtWorkAgain() throws {
        let t3 = try T3Fixture()
        t3.thread("chat"); t3.thread("a")
        t3.session("s", thread: "chat")
        t3.delegated("a", by: "chat", "completed", from: 1, to: 2)
        t3.turn("a", 1, "completed", from: 1, to: 2)
        t3.turn("a", 2, "running", from: 5, to: nil)
        let a = t3.store.lineage(of: [claude("s")])?.threads.first { $0.id == "a" }
        #expect(a?.status == .working && a?.since == T3Fixture.wall(5))
    }

    @Test func anotherSchemaOrNoDatabaseIsNoAnswer() throws {
        let t3 = try T3Fixture()
        t3.run("ALTER TABLE orchestration_v2_projection_subagents RENAME COLUMN origin TO source")
        #expect(t3.store.lineage(of: []) == nil)
        #expect(T3Store(database: URL(fileURLWithPath: "/nonexistent/statev2.sqlite")).lineage(of: []) == nil)
    }
}
