import Foundation

/// T3 Code's own record of its threads: which agent session runs in which thread, and which thread
/// delegated which. Hooks cannot say this. A delegated agent is a process of its own that names no
/// parent, T3 Code stops it when its turn is over, and its record leaves with it.
public struct T3Lineage: Equatable, Sendable {
    public struct Thread: Equatable, Sendable {
        public let id: String
        public let title: String
        /// The project's folder.
        public let folder: String?
        /// The thread whose agent started this one.
        public let parent: String?
        /// The agents' own ids for the thread, latest last: the names their hooks file records under.
        public let sessions: [AgentSessionID]
        /// `working`, `done` or `failed`. T3 Code does not record what an agent asks the user here.
        public let status: AgentStatus
        /// When `status` began, in wall-clock seconds.
        public let since: Double

        public init(id: String, title: String, folder: String?, parent: String?, sessions: [AgentSessionID],
                    status: AgentStatus, since: Double) {
            self.id = id
            self.title = title
            self.folder = folder
            self.parent = parent
            self.sessions = sessions
            self.status = status
            self.since = since
        }
    }

    public var threads: [Thread]

    public init(threads: [Thread] = []) {
        self.threads = threads
    }

    public static let host = "com.t3tools.t3code"

    /// The hooks' sessions, with every chat's agents under it as T3 Code lists them.
    ///
    /// The session of a thread's latest agent speaks for it while that agent is live, because hooks know
    /// more: the tool, a permission. A thread without one is filled in from T3 Code: an agent that finished and was stopped,
    /// a chat stopped while it waits for its agents, an agent whose hooks are not installed.
    ///
    /// A chat is one row, also after it changed agents. It is listed while its own
    /// agent is there or any agent under it is at work. A finished agent whose chat is not listed is
    /// dropped: its result is for the chat, not for the user.
    public func merged(into heard: [AgentSession], wallNow: Double, now: Instant) -> [AgentSession] {
        let byID = Dictionary(threads.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let threadOf = Dictionary(threads.flatMap { t in t.sessions.map { ($0, t.id) } }, uniquingKeysWith: { a, _ in a })
        let live = heard.filter { $0.liveness != .exited }
        // an agent the thread has moved on from can still be running
        let speakers = live.reduce(into: [String: AgentSession]()) { speakers, session in
            guard let thread = threadOf[session.id].flatMap({ byID[$0] }), thread.sessions.last == session.id else { return }
            speakers[thread.id] = thread.updating(session, wallNow: wallNow, now: now)
        }
        func chat(of thread: Thread) -> Thread {
            var top = thread
            var seen: Set = [thread.id]
            while let next = top.parent.flatMap({ byID[$0] }), seen.insert(next.id).inserted { top = next }
            return top
        }
        let chats = threads.reduce(into: [String: Thread]()) { $0[$1.id] = chat(of: $1) }

        var rows: [String: AgentSession] = [:]
        for thread in threads {
            guard let top = chats[thread.id], rows[top.id] == nil else { continue }
            if let speaker = speakers[top.id] {
                rows[top.id] = speaker
            } else if (speakers[thread.id]?.status ?? thread.status).isFinished == false {
                rows[top.id] = top.session(wallNow: wallNow, now: now)
            }
        }

        var merged: [AgentSession] = heard.compactMap { session in
            // a subagent T3 Code has no row for goes where the session that started it does
            let own = threadOf[session.id]
            guard let thread = (own ?? session.parent.flatMap { threadOf[$0] }).flatMap({ byID[$0] }),
                  let top = chats[thread.id] else { return session }
            guard let row = rows[top.id] else { return nil }
            guard own != nil else {
                var s = session
                s.owner = row.id
                return s
            }
            guard var s = speakers[thread.id], s.id == session.id else { return nil }
            if thread.id != top.id {
                s.owner = row.id
                s.name = thread.title
            } else {
                // the shell's folder moves with every cd, the chat's project does not
                s.project = top.project ?? s.project
            }
            return s
        }
        for thread in threads where speakers[thread.id] == nil {
            guard let top = chats[thread.id], let row = rows[top.id] else { continue }
            var s = thread.session(wallNow: wallNow, now: now)
            if thread.id != top.id {
                s.owner = row.id
                s.name = thread.title
            }
            merged.append(s)
        }
        return merged
    }

    /// Whether T3 Code's record can change without a hook reporting it: an agent at work that no hook
    /// speaks for, or a session of T3 Code's that it has not filed yet.
    public func awaitsNews(of heard: [AgentSession]) -> Bool {
        let live = Set(heard.filter { $0.liveness != .exited }.map(\.id))
        let known = Set(threads.flatMap(\.sessions))
        return threads.contains { !$0.status.isFinished && live.isDisjoint(with: $0.sessions) }
            || heard.contains { $0.host == Self.host && $0.parent == nil && $0.liveness != .exited && !known.contains($0.id) }
    }
}

private extension T3Lineage.Thread {
    var project: String? { folder.map { URL(fileURLWithPath: $0).lastPathComponent } }

    /// The session as its hooks left it, unless T3 Code has heard since that its turn ended or a new one
    /// began: a stopped turn may fire no hook, and a new turn's first hook takes a moment.
    func updating(_ session: AgentSession, wallNow: Double, now: Instant) -> AgentSession {
        let own = self.session(wallNow: wallNow, now: now)
        guard own.since > session.lastHeard, status.isFinished != session.status.isFinished else { return session }
        var s = session
        s.status = own.status
        s.since = own.since
        s.stamp = own.stamp
        s.lastHeard = own.lastHeard
        return s
    }

    /// The thread as a session, for one no live agent speaks for.
    func session(wallNow: Double, now: Instant) -> AgentSession {
        let id = sessions.last ?? AgentSessionID(tool: .claude, session: id)
        let record = AgentRecord(tool: id.tool, session: id.session, cwd: folder, status: status, toolName: nil,
                                 since: since, updated: since, ended: false, pid: nil, pidStart: nil, host: T3Lineage.host)
        return AgentSession(record: record, liveness: .alive, wallNow: wallNow, now: now)
    }
}
