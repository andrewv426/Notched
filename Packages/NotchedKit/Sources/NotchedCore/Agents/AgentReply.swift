import Darwin
import Foundation

/// Which blocking hook is waiting on the user's answer.
public enum AgentReplyKind: String, Codable, Equatable, Sendable {
    case permission
    case question
}

/// What the user chose for a waiting agent prompt.
public enum AgentReplyDecision: Equatable, Sendable {
    case allow
    case deny(String?)
    /// One answer for each question, in order.
    case answer([String])
    case passthrough
}

/// What a waiting agent asks, and so which answers its row offers.
public enum AgentPrompt: Equatable, Sendable {
    case permission
    case plan
    case question

    /// What sending `text` from the composer means. Nil when there is nothing to send. A permission can
    /// be denied without a reason.
    public func decision(typed text: String) -> AgentReplyDecision? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .permission: return .deny(text.isEmpty ? nil : text)
        case .plan: return text.isEmpty ? nil : .deny(text)
        case .question: return text.isEmpty ? nil : .answer([text])
        }
    }

    /// How the prompt stands once `decision` has reached the agent. Nil for one handed back to its app.
    func answer(_ decision: AgentReplyDecision) -> AgentAnswer? {
        switch (self, decision) {
        case (_, .passthrough): nil
        case (.question, _): .replied
        case (.plan, .allow): .approved
        case (.plan, _): .sentBack
        case (.permission, .allow): .allowed
        case (.permission, _): .denied
        }
    }
}

/// What the user told an agent from Notched.
public enum AgentAnswer: Equatable, Sendable {
    case allowed, denied, approved, sentBack, replied
}

/// One reply the shell should deliver over the reply socket, once per `id`.
public struct AgentReplyRequest: Equatable, Sendable {
    public let id: Int
    public let session: AgentSessionID
    public let token: String
    public let decision: AgentReplyDecision

    public init(id: Int, session: AgentSessionID, token: String, decision: AgentReplyDecision) {
        self.id = id
        self.session = session
        self.token = token
        self.decision = decision
    }
}

/// Inline reply state for one waiting session on the Agents page.
public struct AgentReplyComposer: Equatable, Sendable {
    public let session: AgentSessionID
    public let token: String
    public let stamp: Double
    /// What was answered to the questions before the one on show.
    public var answers: [String] = []
    public var text: String
    public var isSending: Bool
    public var error: String?

    public init(session: AgentSessionID, token: String, stamp: Double, text: String = "",
                isSending: Bool = false, error: String? = nil) {
        self.session = session
        self.token = token
        self.stamp = stamp
        self.text = text
        self.isSending = isSending
        self.error = error
    }
}

/// JSON-line codecs for the local reply socket and stdout formatters for each agent's hook protocol.
public enum AgentReplyWire {
    public struct Registration: Codable, Equatable, Sendable {
        public let token: String
        public let tool: AgentTool
        public let session: String
        public let kind: AgentReplyKind

        public init(token: String, tool: AgentTool, session: String, kind: AgentReplyKind) {
            self.token = token
            self.tool = tool
            self.session = session
            self.kind = kind
        }
    }

    private struct DecisionMessage: Codable {
        let behavior: String
        let message: String?
        var answers: [String]?
    }

    public static func registrationLine(_ registration: Registration) -> Data {
        var data = (try? JSONEncoder().encode(registration)) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }

    public static func parseRegistration(_ line: Data) -> Registration? {
        try? JSONDecoder().decode(Registration.self, from: line)
    }

    public static func decisionLine(_ decision: AgentReplyDecision) -> Data {
        let wire: DecisionMessage = switch decision {
        case .allow: DecisionMessage(behavior: "allow", message: nil)
        case .deny(let msg): DecisionMessage(behavior: "deny", message: nonEmpty(msg))
        case .answer(let msg): DecisionMessage(behavior: "answer", message: nil, answers: msg)
        case .passthrough: DecisionMessage(behavior: "passthrough", message: nil)
        }
        var data = (try? JSONEncoder().encode(wire)) ?? Data("{\"behavior\":\"passthrough\"}".utf8)
        data.append(0x0A)
        return data
    }

    public static func parseDecision(_ line: Data) -> AgentReplyDecision? {
        guard let wire = try? JSONDecoder().decode(DecisionMessage.self, from: line) else { return nil }
        switch wire.behavior {
        case "allow": return .allow
        case "deny": return .deny(nonEmpty(wire.message))
        case "answer": return .answer(wire.answers ?? [])
        case "passthrough": return .passthrough
        default: return nil
        }
    }

    /// Whether a hook payload is a blocking prompt that Notched can answer over stdout.
    public static func replyKind(payload: Data, tool: AgentTool, event: HookEvent) -> AgentReplyKind? {
        guard let json = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let name = json["hook_event_name"] as? String else { return nil }
        switch (tool, name, event) {
        case (.claude, "PermissionRequest", .permission): return .permission
        case (.claude, "PreToolUse", .question): return .question
        case (.codex, "PermissionRequest", .permission): return .permission
        default: return nil
        }
    }

    /// What `notched-agent` prints to stdout so the coding agent applies the user's decision.
    /// `payload` is what the hook was given: Claude Code runs an allowed plan without asking again only
    /// when its input comes back with the decision.
    public static func hookStdout(tool: AgentTool, kind: AgentReplyKind, decision: AgentReplyDecision,
                                  payload: Data) -> String? {
        if case .passthrough = decision { return tool.hookReply }
        switch kind {
        case .permission:
            struct Decision: Encodable {
                let behavior: String
                let message: String?
            }
            struct Output: Encodable {
                let hookEventName = "PermissionRequest"
                let decision: Decision
            }
            struct Envelope: Encodable {
                let hookSpecificOutput: Output
            }
            let answer: Decision = switch decision {
            case .allow: Decision(behavior: "allow", message: nil)
            case .deny(let msg): Decision(behavior: "deny", message: nonEmpty(msg))
            case .answer(let answers): Decision(behavior: "deny", message: nonEmpty(answers.joined(separator: "\n")))
            case .passthrough: Decision(behavior: "allow", message: nil)
            }
            return encodeJSON(Envelope(hookSpecificOutput: Output(decision: answer)))
        case .question:
            let hook = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
            if let input = allowedInput(hook?["tool_input"] as? [String: Any], decision: decision) {
                let output: [String: Any] = ["hookEventName": "PreToolUse", "permissionDecision": "allow", "updatedInput": input]
                let data = try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output],
                                                       options: [.sortedKeys, .withoutEscapingSlashes])
                return data.map { String(decoding: $0, as: UTF8.self) }
            }
            struct Output: Encodable {
                let hookEventName = "PreToolUse"
                let permissionDecision: String
                let permissionDecisionReason: String?
            }
            struct Envelope: Encodable {
                let hookSpecificOutput: Output
            }
            let output: Output = switch decision {
            case .deny(let msg):
                Output(permissionDecision: "deny", permissionDecisionReason: nonEmpty(msg))
            case .answer(let answers):
                Output(permissionDecision: "deny",
                       permissionDecisionReason: nonEmpty(answers.joined(separator: "\n")).map { "The user answered directly: \($0)" })
            case .allow, .passthrough:
                Output(permissionDecision: "allow", permissionDecisionReason: nil)
            }
            return encodeJSON(Envelope(hookSpecificOutput: output))
        }
    }

    /// The tool's input as the user settled it: a plan as it was, or the questions with their answers.
    /// Nil when the decision is not a yes, or does not answer every question.
    private static func allowedInput(_ input: [String: Any]?, decision: AgentReplyDecision) -> [String: Any]? {
        guard var input else { return nil }
        switch decision {
        case .allow: return input
        case .answer(let answers):
            let asked = (input["questions"] as? [[String: Any]] ?? []).compactMap { $0["question"] as? String }
            guard !asked.isEmpty, asked.count == answers.count else { return nil }
            input["answers"] = Dictionary(zip(asked, answers), uniquingKeysWith: { first, _ in first })
            return input
        case .deny, .passthrough: return nil
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The client half of Notched's agent reply socket: one registration line out, one decision line back.
public enum AgentReplySocket {
    public enum Failure: Error, Equatable, Sendable {
        case unreachable
        case noReply
    }

    public static let environmentKey = "NOTCHED_AGENT_REPLY_SOCKET"

    public static func defaultPath(environment: [String: String], home: URL) -> String {
        if let override = environment[environmentKey], !override.isEmpty {
            return override
        }
        if let inbox = environment[AgentInboxPath.environmentKey], !inbox.isEmpty {
            return URL(fileURLWithPath: inbox, isDirectory: true)
                .deletingLastPathComponent()
                .appendingPathComponent("agent-reply.sock").path
        }
        return home.appendingPathComponent("Library/Application Support/Notched/agent-reply.sock").path
    }

    public static func socketExists(at path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK
    }

    /// Blocks until Notched replies or the timeout expires. Call off the main thread.
    public static func exchange(_ line: Data, path: String, timeout: Duration) throws(Failure) -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .unreachable }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw .unreachable }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        var limit = timeval(tv_sec: Int(timeout.components.seconds), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var noSigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw .unreachable }

        let sent = line.withUnsafeBytes { buffer -> Int in
            var sent = 0
            while sent < buffer.count {
                let n = write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                guard n > 0 else { break }
                sent += n
            }
            return sent
        }
        guard sent == line.count else { throw .noReply }

        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while reply.count < 1 << 20 {
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { break }
            reply.append(contentsOf: chunk[0..<n])
            if chunk[0..<n].contains(0x0A) { break }
        }
        guard let end = reply.firstIndex(of: 0x0A) else { throw .noReply }
        return Data(reply[..<end])
    }
}
