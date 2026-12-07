import Foundation

/// One hook call in agent-neutral terms. `parse` turns each agent's own payload into it, so the
/// status table below is written once for every agent.
public struct HookInput: Equatable, Sendable {
    public let sessionID: String
    public let event: HookEvent
    public let cwd: String?
    /// A subagent sent the event (Claude Code's `agent_id`).
    public let fromSubagent: Bool

    public init(sessionID: String, event: HookEvent, cwd: String? = nil, fromSubagent: Bool = false) {
        self.sessionID = sessionID
        self.event = event
        self.cwd = cwd
        self.fromSubagent = fromSubagent
    }
}

/// What a hook says happened. A tool name rides along where the agent gives one.
public enum HookEvent: Equatable, Sendable {
    /// The user sent a prompt, or the agent began working on one.
    case prompt
    case toolStarted(String?)
    case toolFinished(String?)
    /// The agent asked the user something, or has a plan for them to review.
    case question(String?)
    /// The agent waits for the user to allow a tool.
    case permission(String?)
    case finished
    case failed
    /// The agent process is exiting.
    case ended

    var toolName: String? {
        switch self {
        case .toolStarted(let t), .toolFinished(let t), .question(let t), .permission(let t): t
        case .prompt, .finished, .failed, .ended: nil
        }
    }
}

extension HookInput {
    /// Reads one agent's hook payload. `event` is the event name from the hook's command line, used
    /// when the payload does not name it. Nil for anything that does not affect a session's status.
    ///
    ///   Claude Code  session_id   hook_event_name  cwd               tool_name
    ///   Codex        session_id   hook_event_name  cwd               tool_name
    ///   Cursor       session_id ¹ hook_event_name  workspace_roots₀  tool_name
    ///   Antigravity  conversationId hookEventName  cwd ²             toolCall.name
    ///
    /// ¹ Or `conversation_id`. ² Or `workspacePaths₀`.
    public static func parse(_ data: Data, tool: AgentTool, event fallback: String? = nil) -> HookInput? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func text(_ key: String) -> String? { (json[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func first(_ key: String) -> String? { (json[key] as? [String])?.first { !$0.isEmpty } }

        let session: String?, name: String?, cwd: String?
        switch tool {
        case .claude, .codex:
            (session, name, cwd) = (text("session_id"), text("hook_event_name"), text("cwd"))
        case .cursor:
            (session, name, cwd) = (text("session_id") ?? text("conversation_id"), text("hook_event_name"),
                                    first("workspace_roots"))
        case .antigravity:
            (session, name, cwd) = (text("conversationId"), text("hookEventName"), text("cwd") ?? first("workspacePaths"))
        }
        guard let session, let name = name ?? fallback else { return nil }

        let toolName = tool == .antigravity ? (json["toolCall"] as? [String: Any])?["name"] as? String : text("tool_name")
        let event: HookEvent? = switch tool {
        case .claude: claude(name, tool: toolName, notification: text("notification_type"))
        case .codex: codex(name, tool: toolName)
        case .cursor: cursor(name, tool: toolName, status: text("status"))
        case .antigravity: antigravity(name, tool: toolName, termination: text("terminationReason"))
        }
        guard let event else { return nil }
        return HookInput(sessionID: session, event: event, cwd: cwd, fromSubagent: text("agent_id") != nil)
    }

    private static func claude(_ name: String, tool: String?, notification: String?) -> HookEvent? {
        switch name {
        case "UserPromptSubmit": .prompt
        case "PreToolUse": ["AskUserQuestion", "ExitPlanMode"].contains(tool) ? .question(tool) : .toolStarted(tool)
        case "PermissionRequest": .permission(tool)
        case "Notification":
            switch notification {
            case "permission_prompt": .permission(nil)
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input": .question(nil)
            default: nil
            }
        case "PostToolUse", "PostToolUseFailure", "PermissionDenied": .toolFinished(tool)
        case "Stop": .finished
        case "StopFailure": .failed
        case "SessionEnd": .ended
        default: nil
        }
    }

    /// `Interrupt` (the user pressed Esc) ends the turn like `Stop`, or the session would read
    /// "working" until Codex closes it.
    private static func codex(_ name: String, tool: String?) -> HookEvent? {
        switch name {
        case "UserPromptSubmit": .prompt
        case "PreToolUse": .toolStarted(tool)
        case "PermissionRequest": .permission(tool)
        case "PostToolUse": .toolFinished(tool)
        case "Stop", "Interrupt": .finished
        case "SessionEnd": .ended
        default: nil
        }
    }

    /// Cursor has no event for a permission prompt, so a Cursor agent waiting on the user reads
    /// "working".
    private static func cursor(_ name: String, tool: String?, status: String?) -> HookEvent? {
        switch name {
        case "beforeSubmitPrompt": .prompt
        case "preToolUse": .toolStarted(tool)
        case "postToolUse", "postToolUseFailure": .toolFinished(tool)
        case "stop": status == "error" ? .failed : .finished
        case "sessionEnd": .ended
        default: nil
        }
    }

    /// Antigravity runs `PreInvocation` before each model call of a turn, and has no permission or
    /// session-end event. `PreToolUse` is left alone: its stdout is a permission decision.
    private static func antigravity(_ name: String, tool: String?, termination: String?) -> HookEvent? {
        switch name {
        case "PreInvocation": .prompt
        case "PostToolUse": .toolFinished(tool)
        case "Stop": termination == "ERROR" ? .failed : .finished
        default: nil
        }
    }
}

/// What the helper finds out about the process that ran the hook.
public struct HookContext: Equatable, Sendable {
    public let tool: AgentTool
    public let pid: Int32?
    public let pidStart: Double?
    public let host: String?

    public init(tool: AgentTool, pid: Int32?, pidStart: Double?, host: String?) {
        self.tool = tool
        self.pid = pid
        self.pidStart = pidStart
        self.host = host
    }
}

/// Turns one hook event into the session's next record. Pure, so every row of the table is a unit test.
public enum HookMapping {
    /// What an event does to a session.
    enum Change: Equatable {
        case status(AgentStatus)
        /// The agent process is exiting. The status stays: a finished turn must outlive the process,
        /// because T3 Code stops `claude` after every turn.
        case end
    }

    ///   event                      | change
    ///   prompt                     | working
    ///   toolStarted, toolFinished  | working ¹
    ///   question                   | question
    ///   permission                 | permission
    ///   finished                   | done
    ///   failed                     | failed
    ///   ended                      | end
    ///
    /// ¹ Not when a subagent sends it after the turn finished: a background subagent must not reopen it.
    static func change(for input: HookInput, previous: AgentRecord?) -> Change? {
        switch input.event {
        case .prompt: .status(.working)
        case .toolStarted, .toolFinished: input.fromSubagent && previous?.status.isFinished == true ? nil : .status(.working)
        case .question: .status(.question)
        case .permission: .status(.permission)
        case .finished: .status(.done)
        case .failed: .status(.failed)
        case .ended: .end
        }
    }

    /// The record to write, or nil to write nothing. `since` is kept while the status repeats, so a
    /// stream of tool calls does not reset how long the agent has been working, or what was seen.
    public static func next(_ input: HookInput, previous: AgentRecord?, context: HookContext,
                            wallNow: Double) -> AgentRecord? {
        guard let change = change(for: input, previous: previous) else { return nil }
        switch change {
        case .end:
            guard var record = previous else { return nil }
            record.ended = true
            record.updated = wallNow
            return record
        case .status(let status):
            // A permission notification names no tool; the permission it announces is for the tool just started.
            let toolName = input.event.toolName ?? (status == .permission ? previous?.toolName : nil)
            return AgentRecord(
                tool: context.tool, session: input.sessionID, cwd: input.cwd ?? previous?.cwd,
                status: status, toolName: toolName,
                since: previous?.status == status ? previous?.since ?? wallNow : wallNow,
                updated: wallNow, ended: false,
                pid: context.pid, pidStart: context.pidStart, host: context.host ?? previous?.host)
        }
    }
}
