import Foundation

/// The coding agent a session belongs to. Hooks name it on the command line (`notched-agent hook codex`).
/// Each one reads its hooks from its own config in the home folder, so they fire the same whether
/// the agent runs in a terminal, its own app, or T3 Code.
public enum AgentTool: String, Codable, Hashable, Sendable, CaseIterable {
    /// Claude Code: `~/.claude/settings.json`.
    case claude
    /// Codex, from the CLI, the ChatGPT app or T3 Code: `~/.codex/hooks.json`.
    case codex
    /// Cursor's agent, in the editor or `cursor-agent`: `~/.cursor/hooks.json`.
    case cursor
    /// Antigravity, in the editor or `agy`: `~/.gemini/config/hooks.json`.
    case antigravity

    public var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .antigravity: "Antigravity"
        }
    }

    /// What the helper prints so the agent reads the hook as a no-op. Codex expects JSON from a Stop
    /// hook, and Antigravity reads its hooks' stdout as a decision; `{}` decides nothing for either.
    /// Claude Code and Cursor take empty output as "carry on".
    public var hookReply: String? {
        switch self {
        case .codex, .antigravity: "{}"
        case .claude, .cursor: nil
        }
    }
}

/// What a session is doing, as its hooks last reported it.
public enum AgentStatus: String, Codable, Hashable, Sendable {
    case working
    /// Waiting for the user to allow a tool.
    case permission
    /// Asked the user something, or has a plan for them to review.
    case question
    /// The turn ended.
    case done
    /// The turn ended on an error (an API failure, for example).
    case failed

    public var needsInput: Bool { self == .permission || self == .question }
    public var isFinished: Bool { self == .done || self == .failed }
}

/// One session's file in the inbox, written by `notched-agent` and read by the app. It crosses
/// processes, so its times are wall-clock seconds since 1970; `AgentSession` converts them at the
/// boundary.
public struct AgentRecord: Codable, Equatable, Sendable {
    public static let version = 1

    public var v: Int
    public var tool: AgentTool
    public var session: String
    public var cwd: String?
    public var status: AgentStatus
    /// The tool the agent last started, finished or asked about, such as `Bash`.
    public var toolName: String?
    /// When `status` began. Reporting the same status again keeps it, so it identifies the status.
    public var since: Double
    /// When any hook last wrote this file.
    public var updated: Double
    /// The agent process said it is exiting (`SessionEnd`).
    public var ended: Bool
    /// The agent process and its start time, so a reused pid does not count as the same process.
    public var pid: Int32?
    public var pidStart: Double?
    /// The bundle id of the app the agent runs in (`__CFBundleIdentifier`): Terminal, T3 Code, …
    public var host: String?
    public var promptPreview: String?
    public var toolDetail: String?
    /// The session that started this one, for a subagent. Only ever set from what a hook reported.
    public var parent: String?
    /// What a subagent is called: its type or its task, where the agent says.
    public var name: String?
    /// The T3 Code thread the agent runs in (`T3CODE_THREAD_ID`).
    public var thread: String?
    /// For a thread T3 Code delegated, the thread whose agent started it.
    public var delegator: String?

    public init(tool: AgentTool, session: String, cwd: String?, status: AgentStatus, toolName: String?,
                since: Double, updated: Double, ended: Bool, pid: Int32?, pidStart: Double?, host: String?,
                promptPreview: String? = nil, toolDetail: String? = nil, parent: String? = nil, name: String? = nil,
                thread: String? = nil, delegator: String? = nil) {
        v = Self.version
        self.tool = tool
        self.session = session
        self.cwd = cwd
        self.status = status
        self.toolName = toolName
        self.since = since
        self.updated = updated
        self.ended = ended
        self.pid = pid
        self.pidStart = pidStart
        self.host = host
        self.promptPreview = promptPreview
        self.toolDetail = toolDetail
        self.parent = parent
        self.name = name
        self.thread = thread
        self.delegator = delegator
    }

    /// `<tool>-<session>.json`. Nil for a session id that is not a safe file name, so a hook can never
    /// write outside the inbox.
    public static func fileName(tool: AgentTool, session: String) -> String? {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard (1...128).contains(session.count), session.allSatisfy(allowed.contains) else { return nil }
        return "\(tool.rawValue)-\(session).json"
    }

    /// T3 Code stops an idle agent, so a thread waiting on threads it delegated often has no process left.
    /// Reads such a session as alive, so it stays listed for them to fold under.
    public static func holdingWaiting(_ read: [(record: AgentRecord, liveness: Liveness)]) -> [(record: AgentRecord, liveness: Liveness)] {
        var busy = read.filter { !$0.record.status.isFinished && $0.record.effective($0.liveness) != .exited }.map(\.record)
        var waiting: Set<String> = []
        // a sender of a sender waits too
        while let next = busy.popLast() {
            guard let sender = next.delegator, waiting.insert(sender).inserted else { continue }
            busy += read.map(\.record).filter { $0.thread == sender && $0.parent == nil }
        }
        // only hold the latest record for a waiting thread, and not if a live one already speaks for it
        var liveThreads: Set<String> = []
        var latestByThread: [String: Int] = [:]
        for (i, entry) in read.enumerated() where entry.record.parent == nil {
            guard let thread = entry.record.thread else { continue }
            if entry.record.effective(entry.liveness) != .exited {
                liveThreads.insert(thread)
            } else if entry.record.status.isFinished, waiting.contains(thread) {
                if let prev = latestByThread[thread], read[prev].record.updated >= entry.record.updated { continue }
                latestByThread[thread] = i
            }
        }
        let held = Set(latestByThread.compactMap { liveThreads.contains($0.key) ? nil : $0.value })
        return read.enumerated().map { i, entry in
            var (record, liveness) = entry
            if held.contains(i) {
                record.ended = false
                liveness = .alive
            }
            return (record, liveness)
        }
    }

    /// Whether the app may delete this file: nothing it says can be shown again until a hook writes a
    /// new status. A session whose process has gone or that ended, or an untracked one silent for
    /// `AgentBoard.silence`. A finished turn of a live session stays until the user clears it.
    public func isGarbage(liveness: Liveness, wallNow: Double) -> Bool {
        switch effective(liveness) {
        case .alive: return false
        case .exited: return true
        case .untracked: return wallNow - updated >= AgentBoard.silence.seconds
        }
    }

    /// `ended` overrides what the process table says: the agent announced its exit.
    func effective(_ observed: Liveness) -> Liveness { ended ? .exited : observed }
}

/// Whether the process that wrote a record is still running, as the app observed it.
public enum Liveness: Equatable, Sendable {
    case alive
    case exited
    /// The record has no pid, so only silence can retire it.
    case untracked
}

/// Where hooks write and the app reads: `$NOTCHED_AGENT_INBOX`, otherwise
/// `~/Library/Application Support/Notched/agents`. Tests and the self-test always set the variable.
public enum AgentInboxPath {
    public static let environmentKey = "NOTCHED_AGENT_INBOX"

    public static func directory(environment: [String: String], home: URL) -> URL {
        if let override = environment[environmentKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return home.appendingPathComponent("Library/Application Support/Notched/agents", isDirectory: true)
    }
}
