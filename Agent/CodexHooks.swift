import Foundation
import NotchedCore

/// `notched-agent codex approve|forget <codex program> <hook command>`, run by `agent-hooks.sh`: has Codex
/// trust the hooks that run exactly that command, or forget that it did. Prints `approved` or `forgot`
/// once Codex itself says so.
func changeCodexTrust(_ action: String, program: String, command: String) throws {
    let codex = try CodexServer(program: program)
    defer { codex.close() }
    let hooks = { try CodexTrust.hooks(running: command, in: codex.call("hooks/list", ["cwds": [String]()])) }
    switch action {
    case "approve":
        let new = try hooks().filter { !$0.isTrusted }
        if !new.isEmpty { _ = try codex.call("config/batchWrite", CodexTrust.approving(new)) }
        let now = try hooks()
        guard !now.isEmpty, now.allSatisfy(\.isTrusted) else { throw CodexServer.Failure("Codex does not trust the hooks") }
        print("approved")
    case "forget":
        let old = try hooks().filter(\.isTrusted)
        if !old.isEmpty { _ = try codex.call("config/batchWrite", CodexTrust.forgetting(old)) }
        print("forgot")
    default:
        throw CodexServer.Failure("unknown action: \(action)")
    }
}

/// One `codex app-server`, asked over its stdin and stdout, a JSON object a line.
final class CodexServer {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private let process = Process(), input = Pipe(), output = Pipe()
    private var unread = Data()
    private var lastID = 0

    init(program: String) throws {
        // a server that is gone fails the next read
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = ["app-server"]
        // no project's hooks and settings are in play there
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        // it answers within a second, and the user waits for this. Ending it ends the read
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [process] in process.terminate() }
        _ = try call("initialize", ["clientInfo": ["name": "notched", "title": "Notched", "version": "1"]])
        try send(["method": "initialized"])
    }

    func close() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    /// The JSON of the result. What the server sends in between is not an answer and is skipped.
    func call(_ method: String, _ params: [String: Any]) throws -> Data {
        lastID += 1
        try send(["id": lastID, "method": method, "params": params])
        while let line = readLine() {
            guard let answer = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  answer["id"] as? Int == lastID, answer["method"] == nil else { continue }
            guard let result = answer["result"] else {
                throw Failure("Codex refused \(method): \((answer["error"] as? [String: Any])?["message"] ?? "no reason given")")
            }
            return try JSONSerialization.data(withJSONObject: result)
        }
        throw Failure("Codex did not answer \(method)")
    }

    private func send(_ message: [String: Any]) throws {
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: message) + Data("\n".utf8))
    }

    private func readLine() -> Data? {
        while true {
            if let end = unread.firstIndex(of: 0x0A) {
                defer { unread = Data(unread[unread.index(after: end)...]) }
                return Data(unread[..<end])
            }
            let more = output.fileHandleForReading.availableData
            guard !more.isEmpty else { return nil }
            unread += more
        }
    }
}
