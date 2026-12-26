import Foundation
import NotchedCore
import os

/// Turns the agent inbox (one JSON file per session, written by `notched-agent`) into one
/// `.agents` snapshot event: at start, whenever the directory changes, and whenever an agent
/// process it saw running exits. It decides nothing: liveness is read from the process table, and
/// `AgentRecord.isGarbage` says which files may go.
@MainActor
final class AgentInbox {
    let directory: URL
    private let readBranch: @Sendable (String) -> String?
    private let send: @MainActor ([AgentSession]) -> Void
    private var directoryWatch: DispatchSourceFileSystemObject?
    private var exitWatches: [Int32: DispatchSourceProcess] = [:]
    private var pending = false
    /// The working directories of the last snapshot, and the branch each was on when last read.
    private var folders: Set<String> = []
    private var branches: [String: String] = [:]
    private var isReadingBranches = false
    private static let log = Logger(subsystem: "app.notched.Notched", category: "agents")

    /// Only a test passes its own `readBranch`, to keep a reader waiting.
    init(directory: URL, readBranch: @escaping @Sendable (String) -> String? = AgentInbox.branch,
         send: @escaping @MainActor ([AgentSession]) -> Void) {
        self.directory = directory
        self.readBranch = readBranch
        self.send = send
    }

    func start() {
        guard directoryWatch == nil else { return }
        Self.syncHelper(in: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_EVTONLY)
        if fd >= 0 {
            // A rename into the directory is a write to it.
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleScan() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            directoryWatch = source
        } else {
            Self.log.error("cannot watch \(self.directory.path, privacy: .public)")
        }
        scan()
    }

    /// Coalesces a burst of hook writes (parallel tool calls) into one read.
    private func scheduleScan() {
        guard !pending else { return }
        pending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.pending = false
            self?.scan()
        }
    }

    /// Reads every record and sends the whole snapshot. Safe to call any number of times.
    func scan() {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
        let wallNow = Date().timeIntervalSince1970
        let now = Instant.now
        var sessions: [AgentSession] = []
        var running: Set<Int32> = []
        folders = []
        var read: [(record: AgentRecord, liveness: Liveness)] = []
        var files: [URL] = []
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let file = directory.appendingPathComponent(name)
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? .max) <= 64 * 1024,
                  let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(AgentRecord.self, from: data),
                  record.v == AgentRecord.version else {
                Self.log.info("skipped \(name, privacy: .public): not a readable record")
                continue
            }
            let liveness = Self.liveness(of: record)
            // only a process that is there: a watch on a gone one fires at once, over and over
            if liveness == .alive, let pid = record.pid { running.insert(pid) }
            read.append((record, liveness))
            files.append(file)
        }
        for ((record, liveness), file) in zip(AgentRecord.holdingWaiting(read), files) {
            if record.isGarbage(liveness: liveness, wallNow: wallNow) {
                try? manager.removeItem(at: file)
                continue
            }
            if let cwd = record.cwd { folders.insert(cwd) }
            sessions.append(AgentSession(record: record, liveness: liveness, wallNow: wallNow, now: now,
                                         branch: record.cwd.flatMap { branches[$0] }))
        }
        watchExits(of: running)
        send(sessions)
        readBranches()
    }

    /// Keeps an already-installed helper in sync with the running app, so rebuilding or upgrading
    /// `Notched.app` does not leave hooks running an older binary.
    static func syncHelper(in inbox: URL,
                           bundled: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/notched-agent")) {
        let installed = inbox.deletingLastPathComponent().appendingPathComponent("bin/notched-agent")
        let manager = FileManager.default
        guard manager.fileExists(atPath: installed.path),
              manager.isExecutableFile(atPath: bundled.path),
              let fresh = try? Data(contentsOf: bundled),
              (try? Data(contentsOf: installed)) != fresh else { return }
        let temporary = installed.deletingLastPathComponent().appendingPathComponent(".notched-agent.\(getpid()).tmp")
        guard manager.createFile(atPath: temporary.path, contents: fresh, attributes: [.posixPermissions: 0o755]) else { return }
        if rename(temporary.path, installed.path) != 0 { unlink(temporary.path) }
    }

    /// Reads the branches off the main thread, and scans again if one has changed. In a folder macOS
    /// guards, such as Documents, the first read waits until the user has answered its question.
    /// One read runs at a time, so a waiting one does not collect others behind it.
    private func readBranches() {
        guard !isReadingBranches else { return }
        isReadingBranches = true
        let folders = folders, readBranch = readBranch
        Task {
            let found = await withCheckedContinuation { found in
                DispatchQueue.global(qos: .utility).async {
                    found.resume(returning: folders.reduce(into: [:]) { $0[$1] = readBranch($1) })
                }
            }
            isReadingBranches = false
            guard found != branches || folders != self.folders else { return }
            branches = found
            scan()
        }
    }

    private static func liveness(of record: AgentRecord) -> Liveness {
        guard let pid = record.pid, let start = record.pidStart else { return .untracked }
        return AgentProcess.isRunning(pid: pid, start: start) ? .alive : .exited
    }

    nonisolated static func branch(in cwd: String) -> String? {
        var folder = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        while folder.path != "/" {
            var git = folder.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue {
                    let prefix = "gitdir: "
                    guard let pointer = try? String(contentsOf: git, encoding: .utf8), pointer.hasPrefix(prefix) else { return nil }
                    let path = pointer.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                    git = URL(fileURLWithPath: path, isDirectory: true, relativeTo: folder).standardizedFileURL
                }
                let prefix = "ref: refs/heads/"
                guard let head = try? String(contentsOf: git.appendingPathComponent("HEAD"), encoding: .utf8),
                      head.hasPrefix(prefix) else { return nil }
                return head.dropFirst(prefix.count).trimmingCharacters(in: .newlines)
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    /// One exit watch per running agent process, so a killed agent leaves the notch at once.
    private func watchExits(of pids: Set<Int32>) {
        for (pid, source) in exitWatches where !pids.contains(pid) {
            source.cancel()
            exitWatches[pid] = nil
        }
        for pid in pids where exitWatches[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleScan() } }
            source.resume()
            exitWatches[pid] = source
        }
    }
}
