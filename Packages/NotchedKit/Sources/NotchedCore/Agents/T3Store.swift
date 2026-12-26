import Foundation
import SQLite3

/// Reads `T3Lineage` from T3 Code's database, read-only. The tables are T3 Code's own and can change
/// with any of its updates: a read that fails is nil, and agents are then listed from their hooks alone.
public struct T3Store: Sendable {
    public let database: URL

    public init(database: URL) {
        self.database = database
    }

    public static func standard(home: URL) -> T3Store {
        T3Store(database: home.appendingPathComponent(".t3/userdata/statev2.sqlite"))
    }

    /// The threads of these sessions and of every delegated agent at work, each with the whole family
    /// T3 Code lists it in. A fork is a chat of its own.
    public func lineage(of sessions: [AgentSessionID]) -> T3Lineage? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 50)
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, Self.sql, -1, &query, nil) == SQLITE_OK,
              let ids = try? JSONEncoder().encode(sessions.map(\.session)) else { return nil }
        let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(query, 1, String(decoding: ids, as: UTF8.self), -1, copied) == SQLITE_OK else { return nil }

        func text(_ column: Int32) -> String? { sqlite3_column_text(query, column).map { String(cString: $0) } }
        func time(_ column: Int32) -> Double? {
            sqlite3_column_type(query, column) == SQLITE_NULL ? nil : sqlite3_column_double(query, column)
        }
        var threads: [T3Lineage.Thread] = []
        while true {
            switch sqlite3_step(query) {
            case SQLITE_DONE: return T3Lineage(threads: threads)
            case SQLITE_ROW: break
            default: return nil
            }
            guard let id = text(0), let title = text(1) else { continue }
            let native = text(4).flatMap { try? JSONDecoder().decode([[String?]].self, from: Data($0.utf8)) } ?? []
            let sessions = native.compactMap { pair -> AgentSessionID? in
                guard pair.count == 2, let tool = pair[0].flatMap(Self.tool), let session = pair[1] else { return nil }
                return AgentSessionID(tool: tool, session: session)
            }
            let ended = time(6)
            let status: AgentStatus = ended == nil ? .working : text(5) == "failed" ? .failed : .done
            threads.append(T3Lineage.Thread(id: id, title: title, folder: text(2), parent: text(3), sessions: sessions,
                                            status: status, since: ended ?? time(7) ?? 0))
        }
    }

    private static func tool(_ driver: String) -> AgentTool? {
        driver == "claudeAgent" ? .claude : AgentTool(rawValue: driver)
    }

    /// `subagents` holds one row per delegation, or per subagent an agent started itself. Antigravity's
    /// own are left to its hooks: T3 Code files them under another id, so they would be listed twice.
    /// A thread sent more work after its delegation ended is at work again, so its latest run is asked first.
    private static let sql = """
        WITH RECURSIVE
        sub AS (
          SELECT rowid AS row, * FROM orchestration_v2_projection_subagents
          WHERE origin = 'app_owned' OR driver IN ('claudeAgent', 'codex')
        ),
        seed(id) AS (
          SELECT thread_id FROM orchestration_v2_projection_provider_threads
          WHERE thread_id IS NOT NULL
            AND json_extract(payload_json, '$.nativeThreadRef.nativeId') IN (SELECT value FROM json_each(?1))
          UNION SELECT thread_id FROM sub WHERE origin = 'app_owned' AND completed_at IS NULL
        ),
        up(id) AS (SELECT id FROM seed UNION SELECT sub.thread_id FROM up JOIN sub ON sub.child_thread_id = up.id),
        family(id) AS (
          SELECT id FROM up
          UNION SELECT sub.child_thread_id FROM family JOIN sub ON sub.thread_id = family.id
          WHERE sub.child_thread_id IS NOT NULL
        )
        SELECT t.thread_id, t.title, project.workspace_root, sub.thread_id,
          (SELECT json_group_array(json_array(driver, id)) FROM (
            SELECT p.driver AS driver, json_extract(p.payload_json, '$.nativeThreadRef.nativeId') AS id, p.updated_at AS at
            FROM orchestration_v2_projection_provider_threads AS p
            WHERE p.thread_id = t.thread_id OR p.provider_thread_id = sub.provider_thread_id
            UNION ALL
            SELECT sub.driver, json_extract(sub.payload_json, '$.nativeTaskRef.nativeId'), ''
            WHERE sub.origin = 'provider_native' AND sub.driver = 'claudeAgent'
            ORDER BY at
          )),
          coalesce(sub.status, run.status),
          CASE WHEN run.run_id IS NOT NULL AND run.completed_at IS NULL THEN NULL
            ELSE unixepoch(coalesce(max(sub.completed_at, run.completed_at), sub.completed_at, run.completed_at,
                                    CASE WHEN sub.row IS NULL THEN t.updated_at END), 'subsec') END,
          unixepoch(coalesce(run.requested_at, sub.started_at, t.created_at), 'subsec')
        FROM family
        JOIN orchestration_v2_projection_threads AS t ON t.thread_id = family.id AND t.deleted_at IS NULL
        LEFT JOIN projection_projects AS project ON project.project_id = t.project_id
        LEFT JOIN sub ON sub.row = (
          SELECT row FROM sub WHERE child_thread_id = t.thread_id ORDER BY started_at DESC, row DESC LIMIT 1)
        LEFT JOIN orchestration_v2_projection_runs AS run ON run.thread_id = t.thread_id AND run.ordinal = (
          SELECT max(ordinal) FROM orchestration_v2_projection_runs WHERE thread_id = t.thread_id)
        """
}
