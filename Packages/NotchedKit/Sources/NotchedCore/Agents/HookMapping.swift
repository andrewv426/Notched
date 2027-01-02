import Foundation

/// One hook call in agent-neutral terms. `parse` turns each agent's own payload into it, so the
/// status table below is written once for every agent.
public struct HookInput: Equatable, Sendable {
    public let sessionID: String
    public let event: HookEvent
    public let cwd: String?
    public let promptPreview: String?
    public let toolDetail: String?
    /// What the event is about, in the agent's words: see `AgentRecord.brief`.
    public let brief: String?
    public let questions: [AgentQuestion]?
    /// The subagent the event is about. `sessionID` is then the session that started it.
    public let subagent: Subagent?
    /// A subagent this session's own event names (Claude Code's `Agent` tool result).
    public let launched: Subagent?

    public struct Subagent: Equatable, Sendable {
        public let id: String
        public let name: String?

        public init(id: String, name: String? = nil) {
            self.id = id
            self.name = name
        }
    }

    public init(sessionID: String, event: HookEvent, cwd: String? = nil, subagent: Subagent? = nil,
                launched: Subagent? = nil, promptPreview: String? = nil, toolDetail: String? = nil,
                brief: String? = nil, questions: [AgentQuestion]? = nil) {
        self.sessionID = sessionID
        self.event = event
        self.cwd = cwd
        self.subagent = subagent
        self.launched = launched
        self.promptPreview = promptPreview
        self.toolDetail = toolDetail
        self.brief = brief
        self.questions = questions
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
    ///
    /// Subagents. Claude Code and Codex send theirs under the parent's `session_id` with an `agent_id`.
    /// Antigravity gives each its own `conversationId` and names the parent in `rootConversationId`.
    /// Cursor's `subagentStart` and `subagentStop` carry `parent_conversation_id` and `subagent_id`.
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
        guard var session, let name = name ?? fallback else { return nil }

        let toolCall = json["toolCall"] as? [String: Any]
        let toolName = tool == .antigravity ? toolCall?["name"] as? String : text("tool_name")
        let event: HookEvent? = switch tool {
        case .claude: claude(name, tool: toolName, notification: text("notification_type"))
        case .codex: codex(name, tool: toolName)
        case .cursor: cursor(name, tool: toolName, status: text("status"))
        case .antigravity: antigravity(name, tool: toolName, termination: text("terminationReason"))
        }
        guard let event else { return nil }

        var subagent: Subagent?, launched: Subagent?
        switch tool {
        case .claude, .codex:
            subagent = text("agent_id").map { id in
                Subagent(id: id, name: text("agent_type").flatMap { $0 == "default" ? nil : preview($0) })
            }
            let response = json["tool_response"] as? [String: Any]
            if let id = response?["agentId"] as? String, let title = (response?["description"] as? String).flatMap({ preview($0) }) {
                launched = Subagent(id: id, name: title)
            }
        case .cursor:
            if name == "subagentStart" || name == "subagentStop" {
                subagent = text("subagent_id").map {
                    Subagent(id: $0, name: (text("task") ?? text("subagent_type")).flatMap { preview($0) })
                }
                session = text("parent_conversation_id") ?? session
            }
        case .antigravity:
            if let root = text("rootConversationId"), root != session {
                subagent = Subagent(id: session)
                session = root
            }
        }
        // A start or stop that names no subagent says nothing about the session itself.
        if subagent == nil, name.lowercased().hasPrefix("subagent") { return nil }

        let prompt = event == .prompt ? text(tool == .antigravity ? "lastUserInput" : "prompt") : nil
        let args = (tool == .antigravity ? toolCall?["args"] : json["tool_input"]) as? [String: Any]
        let questions = event == .question("AskUserQuestion") ? questions(args) : nil
        let brief: String? = switch event {
        case .question: questions?.first?.text ?? (args?["plan"] as? String).flatMap(planSummary)
        case .toolStarted, .toolFinished, .permission: (args?["description"] as? String).flatMap { preview($0) }
        case .finished, .failed: text("last_assistant_message").flatMap(summary)
        case .prompt, .ended: nil
        }
        return HookInput(sessionID: session, event: event, cwd: cwd, subagent: subagent, launched: launched,
                         promptPreview: prompt.flatMap { preview($0) }, toolDetail: event.toolName.flatMap { detail($0, args) },
                         brief: brief, questions: questions)
    }

    private static func questions(_ args: [String: Any]?) -> [AgentQuestion]? {
        let asked = (args?["questions"] as? [[String: Any]] ?? []).compactMap { q -> AgentQuestion? in
            guard let text = (q["question"] as? String).flatMap({ preview($0, limit: 400) }) else { return nil }
            let choices = (q["options"] as? [[String: Any]] ?? []).compactMap { option -> AgentQuestion.Choice? in
                guard let label = option["label"] as? String, !label.isEmpty else { return nil }
                return .init(label: label, detail: (option["description"] as? String).flatMap { preview($0, limit: 200) })
            }
            return AgentQuestion(text: text, choices: choices, takesSeveral: q["multiSelect"] as? Bool ?? false)
        }
        return asked.isEmpty ? nil : asked
    }

    /// The first thing a message says, without its Markdown. Agents open with the outcome.
    private static func summary(_ markdown: String) -> String? {
        let (heading, prose) = opening(of: markdown)
        return (prose ?? heading).flatMap { preview($0, limit: 160) }
    }

    /// A plan's title, and how it starts.
    private static func planSummary(_ markdown: String) -> String? {
        let (heading, prose) = opening(of: markdown)
        return preview([heading, prose].compactMap { $0 }.joined(separator: ": "), limit: 160)
    }

    private static func opening(of markdown: String) -> (heading: String?, prose: String?) {
        var heading: String?, isCode = false
        for raw in markdown.prefix(6000).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { isCode.toggle(); continue }
            // code, pictures, tables and rules say nothing in one line
            if isCode || line.hasPrefix("![") || line.hasPrefix("|") || !line.contains(where: \.isLetter) { continue }
            let plain = line
                .replacing(/^(?:[-*+>]|\d+[.)])\s+/, with: "")
                .replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.1) }
                .replacing("**", with: "").replacing("`", with: "")
            if line.hasPrefix("#") {
                heading = heading ?? plain.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
            } else {
                return (heading, plain)
            }
        }
        return (heading, nil)
    }

    private static func detail(_ tool: String, _ args: [String: Any]?) -> String? {
        guard let args else { return nil }
        if let command = (args["command"] ?? args["cmd"] ?? args["CommandLine"]) as? String {
            return preview(command)
        }
        if let path = (args["file_path"] ?? args["path"] ?? args["TargetFile"] ?? args["AbsolutePath"]) as? String,
           !path.isEmpty {
            let file = URL(fileURLWithPath: path).lastPathComponent
            if tool.localizedCaseInsensitiveContains("read") { return preview("Reading \(file)") }
            if ["edit", "write", "patch"].contains(where: tool.localizedCaseInsensitiveContains) {
                return preview("Editing \(file)")
            }
            return preview(file)
        }
        return nil
    }

    private static func preview(_ text: String, limit: Int = 120) -> String? {
        var line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        // a pasted file can be long, and the agent waits for this
        line = redacted(String(line.prefix(1000)))
        let prefix = line.prefix(limit - 1)
        if line.count <= limit { return line }
        let end = prefix.lastIndex(of: " ") ?? prefix.endIndex
        return String(prefix[..<end]) + "…"
    }

    /// The text with "…" for what looks like a password or a key. It goes into a file and shows in the
    /// notch, so a secret in a command should be in neither. Only common shapes are known.
    private static func redacted(_ text: String) -> String {
        text
            //Authorization: Bearer abc, and a bearer token on its own
            .replacing(/(?i)(authorization\\?["']?\s*[:=]\s*\\?["']?)(?:\w+\s+)?[^\s"'\\]+/) { "\($0.1)…" }
            .replacing(/(?i)\b(bearer\s+)(?=\S*\d)[^\s"'\\]+/) { "\($0.1)…" }
            //API_TOKEN=abc, "password": "abc", --api-key abc
            .replacing(/(?i)((?:token|secret|passw(?:or)?d|passphrase|apikey|[_-]key)\\?["']?\s*[:=]\s*|--[\w-]*(?:token|secret|password|key)\s+(?!-))(?:\\?"[^"]*"?|\\?'[^']*'?|[^\s"'=&;][^\s"'&;]*)/) { "\($0.1)…" }
            //curl -u me:abc, postgres://me:abc@host
            .replacing(/(\s(?:-u|--user)\s+[^\s:]+:)[^\s"']+/) { "\($0.1)…" }
            .replacing(/(:\/\/[^\s\/:@]*:)[^\s\/@]+@/) { "\($0.1)…@" }
            //keys that start with a known prefix
            .replacing(/\b(sk-|gh[opsu]_|github_pat_|glpat-|xox[abprs]-|AKIA|AIza|eyJ)[\w.-]{16,}/) { "\($0.1)…" }
    }

    private static func claude(_ name: String, tool: String?, notification: String?) -> HookEvent? {
        switch name {
        case "UserPromptSubmit", "SubagentStart": .prompt
        case "PreToolUse": ["AskUserQuestion", "ExitPlanMode"].contains(tool) ? .question(tool) : .toolStarted(tool)
        case "PermissionRequest": .permission(tool)
        case "Notification":
            switch notification {
            case "permission_prompt": .permission(nil)
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input": .question(nil)
            default: nil
            }
        case "PostToolUse", "PostToolUseFailure", "PermissionDenied": .toolFinished(tool)
        case "Stop", "SubagentStop": .finished
        case "StopFailure": .failed
        case "SessionEnd": .ended
        default: nil
        }
    }

    /// `Interrupt` (the user pressed Esc) ends the turn like `Stop`, or the session would read
    /// "working" until Codex closes it.
    private static func codex(_ name: String, tool: String?) -> HookEvent? {
        switch name {
        case "UserPromptSubmit", "SubagentStart": .prompt
        case "PreToolUse": .toolStarted(tool)
        case "PermissionRequest": .permission(tool)
        case "PostToolUse": .toolFinished(tool)
        case "Stop", "Interrupt", "SubagentStop": .finished
        case "SessionEnd": .ended
        default: nil
        }
    }

    /// Cursor has no event for a permission prompt, so a Cursor agent waiting on the user reads
    /// "working".
    private static func cursor(_ name: String, tool: String?, status: String?) -> HookEvent? {
        switch name {
        case "beforeSubmitPrompt", "subagentStart": .prompt
        case "preToolUse": .toolStarted(tool)
        case "postToolUse", "postToolUseFailure": .toolFinished(tool)
        case "stop", "subagentStop": status == "error" ? .failed : .finished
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
        case .toolStarted, .toolFinished: input.subagent != nil && previous?.status.isFinished == true ? nil : .status(.working)
        case .question: .status(.question)
        case .permission: .status(.permission)
        case .finished: .status(.done)
        case .failed: .status(.failed)
        case .ended: .end
        }
    }

    /// Every record one hook event rewrites. `previous` reads a session's current record.
    ///
    /// A subagent has its own record, so parallel subagents never rewrite each other's file. It is born
    /// from its start event (`.prompt`), so a hooks file without the start event never leaves one stuck
    /// as working: until then its tools and permissions count for the parent.
    public static func writes(_ input: HookInput, context: HookContext, wallNow: Double,
                              previous: (String) -> AgentRecord?) -> [AgentRecord] {
        func parent() -> AgentRecord? {
            next(input, previous: previous(input.sessionID), context: context, wallNow: wallNow)
        }
        guard let subagent = input.subagent else {
            var records = [parent()]
            if let launched = input.launched, var child = previous(launched.id), child.parent == input.sessionID {
                child.name = launched.name
                records.append(child)
            }
            return records.compactMap { $0 }
        }
        let child = previous(subagent.id)
        let usesTool: Bool = switch input.event {
        case .toolStarted, .toolFinished: true
        default: false
        }
        guard child != nil || input.event == .prompt else {
            switch input.event {
            case .toolStarted, .toolFinished, .question, .permission:
                return context.tool == .antigravity ? [] : [parent()].compactMap { $0 }
            case .prompt, .finished, .failed, .ended: return []
            }
        }
        let own = HookInput(sessionID: subagent.id, event: input.event, cwd: input.cwd, subagent: subagent,
                            promptPreview: input.promptPreview, toolDetail: input.toolDetail,
                            brief: input.brief, questions: input.questions)
        var record = next(own, previous: child, context: context, wallNow: wallNow)
        record?.parent = input.sessionID
        record?.name = child?.name ?? subagent.name
        // A subagent running a tool also shows its parent at work, as it did before subagents had records.
        // Not while the parent asks something itself: only its own next event answers that. A permission
        // without a detail is the second notice of this subagent's own prompt, which is now over.
        // An Antigravity subagent is a conversation of its own and never wrote its parent's.
        let asks = previous(input.sessionID).map { $0.status == .question || ($0.status == .permission && $0.toolDetail != nil) }
        let updatesParent = usesTool && context.tool != .antigravity && asks == false
        return [record, updatesParent ? parent() : nil].compactMap { $0 }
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
            // A question's notification names nothing either, and comes while the question is still open.
            let repeats = status.needsInput && input.event.toolName == nil && previous?.status == status
            let toolName = input.event.toolName ?? (status == .permission || repeats ? previous?.toolName : nil)
            let sameTool = toolName != nil && toolName == previous?.toolName
            return AgentRecord(
                tool: context.tool, session: input.sessionID, cwd: input.cwd ?? previous?.cwd,
                status: status, toolName: toolName,
                since: previous?.status == status ? previous?.since ?? wallNow : wallNow,
                updated: wallNow, ended: false,
                pid: context.pid, pidStart: context.pidStart, host: context.host ?? previous?.host,
                promptPreview: input.event == .prompt ? input.promptPreview : previous?.promptPreview,
                toolDetail: input.toolDetail ?? (sameTool ? previous?.toolDetail : nil),
                parent: previous?.parent, name: previous?.name,
                replyToken: repeats ? previous?.replyToken : nil,
                brief: input.brief ?? (repeats || (status == .permission && sameTool) ? previous?.brief : nil),
                questions: input.questions ?? (repeats ? previous?.questions : nil))
        }
    }
}
