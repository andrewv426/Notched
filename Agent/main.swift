import Foundation
import NotchedCore

// notched-agent hook <tool> [event]
//
// Run by an agent's hook with the hook's JSON on stdin. `tool` is claude, codex, cursor or antigravity;
// `event` names the hook for agents whose payload may not. Writes the session's record into the inbox
// with an atomic rename, or deletes it when the session ends, and never blocks on Notched. It always
// exits 0 and prints only the agent's no-op reply, so a broken install or a missing inbox can never slow
// an agent down or change a turn.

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
if let reply = tool.hookReply { FileHandle.standardOutput.write(Data(reply.utf8)) }

let payload = FileHandle.standardInput.readDataToEndOfFile()
guard let input = HookInput.parse(payload, tool: tool, event: arguments.count == 4 ? arguments[3] : nil) else { exit(0) }

let environment = ProcessInfo.processInfo.environment
let inbox = AgentInboxPath.directory(environment: environment, home: FileManager.default.homeDirectoryForCurrentUser)
let agent = AgentProcess.agent(above: getppid())
let context = HookContext(tool: tool, pid: agent?.pid, pidStart: agent?.start, host: environment["__CFBundleIdentifier"])

let records = HookMapping.writes(input, context: context, wallNow: Date().timeIntervalSince1970) { session in
    AgentRecord.fileName(tool: tool, session: session)
        .flatMap { try? Data(contentsOf: inbox.appendingPathComponent($0)) }
        .flatMap { try? JSONDecoder().decode(AgentRecord.self, from: $0) }
}

let manager = FileManager.default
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
    guard let data = try? JSONEncoder().encode(record) else { continue }
    try? manager.createDirectory(at: inbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // A dot file, so the app's scan never reads a half-written record.
    let temporary = inbox.appendingPathComponent(".\(name).\(getpid()).tmp")
    if manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) {
        if rename(temporary.path, inbox.appendingPathComponent(name).path) != 0 { unlink(temporary.path) }
    }
}
exit(0)
