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
    public let status: AgentStatus
    public let toolName: String?
    public let host: String?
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
    public let sessions: [AgentSession]
    public var id: Kind { kind }
}

/// The agents part of `NotchState`. The inbox's latest snapshot, plus what the user has dismissed.
///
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
        sessions = snapshot
        let current = Dictionary(snapshot.map { ($0.id, $0.stamp) }, uniquingKeysWith: { a, _ in a })
        marks = marks.filter { current[$0.key] == $0.value.stamp }
        for s in snapshot where s.status.isFinished && s.since < launchedAt && marks[s.id] == nil {
            marks[s.id] = Mark(stamp: s.stamp, notice: .cleared)
        }
    }

    /// Clears untracked sessions past `silence`. Idempotent.
    mutating func settle(at now: Instant) {
        for s in sessions where notice(s) != .cleared {
            if let end = expiry(of: s), now >= end { marks[s.id] = Mark(stamp: s.stamp, notice: .cleared) }
        }
    }

    /// The user is done with this session's current status: a finished turn leaves, a needs-input
    /// status stops taking the wings. A working session has nothing to dismiss.
    mutating func dismiss(_ id: AgentSessionID) {
        guard let s = visible.first(where: { $0.id == id }), notice(s) == nil, s.status != .working else { return }
        marks[s.id] = Mark(stamp: s.stamp, notice: s.status.isFinished ? .cleared : .seen)
    }

    /// Clear on the Completed group: every finished turn leaves.
    mutating func clearFinished() {
        for s in visible where s.status.isFinished { dismiss(s.id) }
    }

    mutating func activate(_ id: AgentSessionID, at now: Instant) {
        guard let s = visible.first(where: { $0.id == id }) else { return }
        dismiss(id)
        focusRequest = AgentFocusRequest(session: id, host: s.host, at: now)
    }

    // MARK: Projections

    /// Every session to list, most urgent first: needs-input, failed, done; then dismissed
    /// needs-input; then working. Newest first within each group.
    public var visible: [AgentSession] {
        sessions
            .filter { notice($0) != .cleared && $0.liveness != .exited }
            .sorted { (rank($0), $1.since) < (rank($1), $0.since) }
    }

    /// `visible`, split into the page's sections. An empty section is left out.
    public var groups: [AgentGroup] {
        let sessions = visible
        return AgentGroup.Kind.allCases.compactMap { kind in
            let held = sessions.filter { kind.holds($0.status) }
            return held.isEmpty ? nil : AgentGroup(kind: kind, sessions: held)
        }
    }

    /// Undismissed sessions that need the user, most urgent first.
    public var attention: [AgentSession] {
        visible.filter { notice($0) == nil && $0.status != .working }
    }

    public var toReview: [AgentSession] {
        visible.filter { $0.status != .working }
    }

    /// The colour of the badge: the most urgent visible status.
    public var tone: AgentStatus? { visible.first?.status }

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

    private func rank(_ s: AgentSession) -> Int {
        switch s.status {
        case .permission, .question: return notice(s) == nil ? 0 : 3
        case .failed: return 1
        case .done: return 2
        case .working: return 4
        }
    }
}
