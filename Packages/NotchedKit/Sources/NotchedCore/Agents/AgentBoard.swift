import Foundation

public struct AgentSessionID: Hashable, Sendable {
    public let tool: AgentTool
    public let session: String

    public init(tool: AgentTool, session: String) {
        self.tool = tool
        self.session = session
    }
}

/// One session as the domain sees it: a record read from the inbox, with its times on the app's clock.
public struct AgentSession: Equatable, Sendable, Identifiable {
    public let id: AgentSessionID
    /// The last path component of the agent's working directory.
    public let project: String
    public let branch: String?
    public let promptPreview: String?
    public let toolDetail: String?
    public internal(set) var status: AgentStatus
    public let toolName: String?
    public let host: String?
    /// The session that started this one, for a subagent, and what it is called.
    public let parent: AgentSessionID?
    public let name: String?
    public let since: Instant
    /// The record's wall-clock `since`. It identifies the current status exactly, where `since` is
    /// re-derived on every read and moves by microseconds.
    let stamp: Double
    let lastHeard: Instant
    let liveness: Liveness

    /// Converts wall-clock seconds to instants on this process's clock, so the domain keeps one clock.
    /// A time in the future (a clock change) is clamped to `now`.
    public init(record: AgentRecord, liveness: Liveness, wallNow: Double, now: Instant, branch: String? = nil) {
        func instant(_ wall: Double) -> Instant { now.advanced(by: .seconds(-max(0, wallNow - wall))) }
        id = AgentSessionID(tool: record.tool, session: record.session)
        project = record.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? record.session
        self.branch = branch
        promptPreview = record.promptPreview
        toolDetail = record.toolDetail
        status = record.status
        toolName = record.toolName
        host = record.host
        parent = record.parent.map { AgentSessionID(tool: record.tool, session: $0) }
        name = record.name
        since = instant(record.since)
        stamp = record.since
        lastHeard = instant(record.updated)
        self.liveness = record.effective(liveness)
    }
}

/// A row in the open panel was clicked: bring the app the agent runs in to the front, once per `at`.
public struct AgentFocusRequest: Equatable, Sendable {
    public let session: AgentSessionID
    public let host: String?
    public let at: Instant
}

/// The Agents page's sections, in display order.
public struct AgentGroup: Equatable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable, CaseIterable {
        case needsYou, working, completed

        func holds(_ status: AgentStatus) -> Bool {
            switch self {
            case .needsYou: status.needsInput
            case .working: status == .working
            case .completed: status.isFinished
            }
        }
    }

    public let kind: Kind
    public let entries: [AgentEntry]
    public var id: Kind { kind }
    public var sessions: [AgentSession] { entries.map(\.session) }
}

/// One row of the Agents page: a session, with the subagents folded under it.
public struct AgentEntry: Equatable, Sendable, Identifiable {
    public let session: AgentSession
    public let subagents: [AgentSession]
    public let isExpanded: Bool
    public var id: AgentSessionID { session.id }

    /// The subagents drawn under the row. One that needs the user shows even while collapsed.
    public var shown: [AgentSession] { isExpanded ? subagents : subagents.filter(\.status.needsInput) }
    public var working: Int { subagents.count { $0.status == .working } }
}

/// The agents part of `NotchState`. The inbox's latest snapshot, plus what the user has dismissed.
///
/// A subagent is listed only under its parent, never as a session of its own, and leaves with it. Its
/// finished turn calls for nothing; its permission or question does, as its parent's would.
/// A done, failed or needs-input status needs attention until the user dismisses it: its row's
/// clear button, Clear on the Completed group, or clicking the row. Opening the notch dismisses
/// nothing. A dismissed finished turn leaves the list. A dismissed needs-input status stays in the
/// list, because it is still true, but stops taking the wings. A session whose agent is gone (its
/// process exited or it ended) leaves on its own, whatever its status.
public struct AgentBoard: Equatable, Sendable {
    /// A session without a pid that has not reported for this long is gone.
    public static let silence: Duration = .seconds(6 * 60 * 60)

    /// The inbox as last read. A session missing from it is gone.
    public private(set) var sessions: [AgentSession] = []
    /// What the user has done about each session's current status, keyed by session. A mark counts
    /// only while its stamp is the session's: a new status needs attention again.
    var marks: [AgentSessionID: Mark] = [:]
    /// Sessions whose subagents the user has unfolded.
    var expanded: Set<AgentSessionID> = []
    public private(set) var focusRequest: AgentFocusRequest?
    /// Turns that finished before Notched launched count as seen and closed: the agent's own app has
    /// told the user, and a relaunch must not pulse old news.
    let launchedAt: Instant

    struct Mark: Equatable, Sendable {
        let stamp: Double
        var notice: Notice
    }

    enum Notice: Equatable, Sendable {
        /// A needs-input status the user dismissed: listed, but off the wings.
        case seen
        /// Hidden until the status changes.
        case cleared
    }

    init(launchedAt: Instant) {
        self.launchedAt = launchedAt
    }

    // MARK: Changes, called only by `NotchState.reduce`

    mutating func replace(with snapshot: [AgentSession]) {
        // Claude Code announces a subagent's permission prompt a second time under the parent, naming
        // neither the subagent nor the command. The subagent's row already asks.
        let asking = Set(snapshot.filter { $0.status == .permission }.compactMap(\.parent))
        sessions = snapshot.map { session in
            var s = session
            if s.status == .permission, s.toolDetail == nil, asking.contains(s.id) { s.status = .working }
            return s
        }
        expanded.formIntersection(snapshot.map(\.id))
        let current = Dictionary(snapshot.map { ($0.id, $0.stamp) }, uniquingKeysWith: { a, _ in a })
        marks = marks.filter { current[$0.key] == $0.value.stamp }
        for s in snapshot where s.parent == nil && s.status.isFinished && s.since < launchedAt && marks[s.id] == nil {
            marks[s.id] = Mark(stamp: s.stamp, notice: .cleared)
        }
    }

    /// Clears untracked sessions past `silence`. Idempotent.
    mutating func settle(at now: Instant) {
        for s in sessions where notice(s) != .cleared {
            if let end = expiry(of: s), now >= end { marks[s.id] = Mark(stamp: s.stamp, notice: .cleared) }
        }
    }

    /// The user is done with this session's current status: a finished turn leaves, taking its finished
    /// subagents, and a needs-input status stops taking the wings. A working session has nothing to dismiss.
    mutating func dismiss(_ id: AgentSessionID) {
        guard let s = listed(id), notice(s) == nil, s.status != .working else { return }
        marks[s.id] = Mark(stamp: s.stamp, notice: s.status.isFinished ? .cleared : .seen)
        guard s.status.isFinished else { return }
        for child in subagents(of: s) where child.status.isFinished {
            marks[child.id] = Mark(stamp: child.stamp, notice: .cleared)
        }
    }

    /// Clear on the Completed group: every finished turn in it leaves.
    mutating func clearFinished() {
        for s in visible where s.status.isFinished && calling(under: s).isEmpty { dismiss(s.id) }
    }

    /// A click on a session's row also answers for what its subagents ask: the user is going to the app.
    mutating func activate(_ id: AgentSessionID, at now: Instant) {
        guard let s = listed(id) else { return }
        let asking = calling(under: s)
        // a finished subagent has nothing to dismiss, so it stays listed
        if s.parent == nil || s.status.needsInput { dismiss(id) }
        for child in asking { dismiss(child.id) }
        focusRequest = AgentFocusRequest(session: id, host: s.host, at: now)
    }

    mutating func toggleSubagents(of id: AgentSessionID) {
        if expanded.remove(id) == nil { expanded.insert(id) }
    }

    // MARK: Projections

    /// Every session to list, most urgent first: needs-input, failed, done; then dismissed
    /// needs-input; then working. Newest first within each group. A session is as urgent as its most
    /// urgent subagent, and one the user cleared comes back while a subagent asks for them.
    public var visible: [AgentSession] {
        sessions
            .filter { s in
                s.parent == nil && s.liveness != .exited
                    && (notice(s) != .cleared || calling(under: s).contains { notice($0) == nil })
            }
            .map { s in (s, ([s] + calling(under: s)).map(rank).min() ?? rank(s)) }
            .sorted { ($0.1, $1.0.since) < ($1.1, $0.0.since) }
            .map(\.0)
    }

    /// The subagents listed under a session: what needs the user, then what runs, then what is over.
    private func subagents(of s: AgentSession) -> [AgentSession] {
        sessions
            .filter { $0.parent == s.id && $0.liveness != .exited && notice($0) != .cleared }
            .sorted { (order($0), $1.since, $0.id.session) < (order($1), $0.since, $1.id.session) }
    }

    /// The subagents that need the user.
    private func calling(under s: AgentSession) -> [AgentSession] {
        subagents(of: s).filter(\.status.needsInput)
    }

    private func listed(_ id: AgentSessionID) -> AgentSession? {
        visible.flatMap { [$0] + subagents(of: $0) }.first { $0.id == id }
    }

    /// `visible`, split into the page's sections. An empty section is left out.
    public var groups: [AgentGroup] {
        let entries = visible.map { AgentEntry(session: $0, subagents: subagents(of: $0), isExpanded: expanded.contains($0.id)) }
        return AgentGroup.Kind.allCases.compactMap { kind in
            let held = entries.filter { entry in
                let asks = entry.subagents.contains { $0.status.needsInput }
                return asks ? kind == .needsYou : kind.holds(entry.session.status)
            }
            return held.isEmpty ? nil : AgentGroup(kind: kind, entries: held)
        }
    }

    /// Undismissed sessions and subagents that need the user, most urgent first.
    public var attention: [AgentSession] {
        toReview.filter { notice($0) == nil }
    }

    /// Every session that is not at work, and every subagent that needs the user.
    public var toReview: [AgentSession] {
        visible
            .flatMap { s in (s.status != .working && notice(s) != .cleared ? [s] : []) + calling(under: s) }
            .sorted { (rank($0), $1.since) < (rank($1), $0.since) }
    }

    /// The colour of the badge: the most urgent visible status.
    public var tone: AgentStatus? {
        visible.flatMap { [$0] + calling(under: $0) }.min { rank($0) < rank($1) }?.status
    }

    /// Whether the user has dismissed this session's current status.
    public func isDismissed(_ s: AgentSession) -> Bool { notice(s) != nil }

    /// The earliest instant a session expires on its own.
    var deadline: Instant? {
        sessions.filter { notice($0) != .cleared }.compactMap(expiry(of:)).min()
    }

    private func notice(_ s: AgentSession) -> Notice? {
        marks[s.id].flatMap { $0.stamp == s.stamp ? $0.notice : nil }
    }

    private func expiry(of s: AgentSession) -> Instant? {
        s.liveness == .untracked ? s.lastHeard.advanced(by: Self.silence) : nil
    }

    private func order(_ s: AgentSession) -> Int {
        s.status.needsInput ? 0 : s.status == .working ? 1 : 2
    }

    private func rank(_ s: AgentSession) -> Int {
        switch s.status {
        case .permission, .question: return notice(s) == nil ? 0 : 3
        case .failed: return 1
        case .done: return 2
        case .working: return 4
        }
    }
}
