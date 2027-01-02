import Foundation
import NotchedCore

// notched-agent hook <tool> [event]
//
// Run by an agent's hook with the hook's JSON on stdin. `tool` is claude, codex, cursor or antigravity;
// `event` names the hook for agents whose payload may not. Writes the session's record into the inbox
// with an atomic rename, or deletes it when the session ends. For replyable prompts when Notched's
// reply socket is listening, waits for the user's decision and prints it to stdout; otherwise prints
// the agent's no-op reply and exits 0 immediately.

let arguments = CommandLine.arguments
if arguments.count == 5, arguments[1] == "codex" {
    do {
        try changeCodexTrust(arguments[2], program: arguments[3], command: arguments[4])
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
}
guard (3...4).contains(arguments.count), arguments[1] == "hook", let tool = AgentTool(rawValue: arguments[2]) else { exit(0) }

func writeStdout(_ text: String?) {
    if let text { FileHandle.standardOutput.write(Data(text.utf8)) }
}

let payload = FileHandle.standardInput.readDataToEndOfFile()
guard let input = HookInput.parse(payload, tool: tool, event: arguments.count == 4 ? arguments[3] : nil) else {
    writeStdout(tool.hookReply)
    exit(0)
}

let environment = ProcessInfo.processInfo.environment
let home = FileManager.default.homeDirectoryForCurrentUser
let inbox = AgentInboxPath.directory(environment: environment, home: home)
let agent = AgentProcess.agent(above: getppid())
let context = HookContext(tool: tool, pid: agent?.pid, pidStart: agent?.start, host: environment["__CFBundleIdentifier"])

let records = HookMapping.writes(input, context: context, wallNow: Date().timeIntervalSince1970) { session in
    AgentRecord.fileName(tool: tool, session: session)
        .flatMap { try? Data(contentsOf: inbox.appendingPathComponent($0)) }
        .flatMap { try? JSONDecoder().decode(AgentRecord.self, from: $0) }
}

func writeAtomically(_ record: AgentRecord, name: String, in inbox: URL) {
    let manager = FileManager.default
    guard let data = try? JSONEncoder().encode(record) else { return }
    try? manager.createDirectory(at: inbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // A dot file, so the app's scan never reads a half-written record.
    let temporary = inbox.appendingPathComponent(".\(name).\(getpid()).tmp")
    if manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) {
        if rename(temporary.path, inbox.appendingPathComponent(name).path) != 0 { unlink(temporary.path) }
    }
}

let socketPath = AgentReplySocket.defaultPath(environment: environment, home: home)
let replyTarget: (session: String, kind: AgentReplyKind, token: String)? = {
    guard let kind = AgentReplyWire.replyKind(payload: payload, tool: tool, event: input.event),
          let primary = records.first, !primary.ended,
          AgentReplySocket.socketExists(at: socketPath) else { return nil }
    return (primary.session, kind, UUID().uuidString)
}()

if replyTarget == nil {
    writeStdout(tool.hookReply)
}

for var record in records {
    guard let name = AgentRecord.fileName(tool: tool, session: record.session) else { continue }
    // the app would delete it, but it may not be running, and the record quotes the prompt
    if record.ended {
        unlink(inbox.appendingPathComponent(name).path)
        continue
    }
    let place = record.cwd.flatMap(GitPlace.init)
    record.project = place?.project
    record.branch = place?.branch
    if let replyTarget, record.session == replyTarget.session {
        record.replyToken = replyTarget.token
    }
    writeAtomically(record, name: name, in: inbox)
}

if let replyTarget {
    let registration = AgentReplyWire.Registration(
        token: replyTarget.token, tool: tool, session: replyTarget.session, kind: replyTarget.kind
    )
    let decision: AgentReplyDecision
    if let replyData = try? AgentReplySocket.exchange(
        AgentReplyWire.registrationLine(registration), path: socketPath, timeout: .seconds(115)
    ), let parsed = AgentReplyWire.parseDecision(replyData) {
        decision = parsed
    } else {
        decision = .passthrough
    }
    writeStdout(AgentReplyWire.hookStdout(tool: tool, kind: replyTarget.kind, decision: decision, payload: payload))

    if let name = AgentRecord.fileName(tool: tool, session: replyTarget.session),
       let data = try? Data(contentsOf: inbox.appendingPathComponent(name)),
       var current = try? JSONDecoder().decode(AgentRecord.self, from: data),
       current.replyToken == replyTarget.token {
        current.replyToken = nil
        writeAtomically(current, name: name, in: inbox)
    }
}
exit(0)
