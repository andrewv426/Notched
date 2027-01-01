import Foundation
import NotchedCore
import os

/// Turns the agent inbox (one JSON file per session, written by `notched-agent`) into one
/// `.agents` snapshot event: at start, whenever the directory changes, and whenever an agent
/// process it saw running exits. T3 Code's own record of its threads joins each snapshot, because hooks
/// do not say which agent a chat started. It never opens a project's folder: the helper names the project
/// and branch in the record (`GitPlace`). It decides nothing: liveness is read from the process table,
/// `AgentRecord.isGarbage` says which files may go, and `T3Lineage.merged` what is listed.
@MainActor
final class AgentInbox {
    let directory: URL
    /// Nil until the user explicitly allows the local T3 Code integration.
    private var t3: T3Store?
    private let send: @MainActor ([AgentSession]) -> Void
    private var directoryWatch: DispatchSourceFileSystemObject?
    private var exitWatches: [Int32: DispatchSourceProcess] = [:]
    private var pending = false
    private var lineage = T3Lineage()
    /// The sessions `lineage` was read for.
    private var lineageSessions: Set<AgentSessionID> = []
    private var lineageRead: Task<Void, Never>?
    private var needsLineageAgain = false
    private var recheck: Task<Void, Never>?
    private static let log = Logger(subsystem: "app.notched.Notched", category: "agents")

    init(directory: URL, t3: T3Store? = nil, send: @escaping @MainActor ([AgentSession]) -> Void) {
        self.directory = directory
        self.t3 = t3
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

    /// Drop cached titles immediately. A read already in flight must not restore them.
    func setT3Store(_ store: T3Store?) {
        lineageRead?.cancel()
        lineageRead = nil
        recheck?.cancel()
        recheck = nil
        needsLineageAgain = false
        lineage = T3Lineage()
        lineageSessions = []
        t3 = store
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
        let sessions = readRecords()
        // a new session waits for its thread, or one a chat started would first show as a row of its own
        if t3 == nil || lineageSessions.isSuperset(of: sessions.map(\.id)) {
            send(lineage.merged(into: sessions, wallNow: Date().timeIntervalSince1970, now: .now))
        }
        readLineage(of: sessions)
    }

    private func readRecords() -> [AgentSession] {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
        let wallNow = Date().timeIntervalSince1970
        let now = Instant.now
        var sessions: [AgentSession] = []
        var running: Set<Int32> = []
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
            if record.isGarbage(liveness: liveness, wallNow: wallNow) {
                try? manager.removeItem(at: file)
                continue
            }
            sessions.append(AgentSession(record: record, liveness: liveness, wallNow: wallNow, now: now))
        }
        watchExits(of: running)
        return sessions
    }

    /// Reads T3 Code's threads off the main thread, and scans again if they changed. One read runs at a
    /// time, and a scan during one asks for another. A failed read keeps the last answer.
    private func readLineage(of sessions: [AgentSession]) {
        guard let t3 else { return }
        guard lineageRead == nil else { return needsLineageAgain = true }
        needsLineageAgain = false
        let ids = sessions.map(\.id)
        lineageRead = Task {
            guard !Task.isCancelled else { return }
            let found = await withCheckedContinuation { found in
                DispatchQueue.global(qos: .userInitiated).async {
                    // rows left "running" by a T3 Code that is gone say nothing
                    found.resume(returning: Self.isRunning(t3) ? t3.lineage(of: ids) : T3Lineage())
                }
            }
            guard !Task.isCancelled else { return }
            lineageRead = nil
            let isNews = needsLineageAgain || lineageSessions != Set(ids) || found.map { $0 != lineage } == true
            lineage = found ?? lineage
            lineageSessions = Set(ids)
            if isNews { scan() }
            recheckLineage(awaited: found != nil && lineage.awaitsNews(of: sessions))
        }
    }

    /// Asks again in a while, for as long as T3 Code may know something no hook will report.
    private func recheckLineage(awaited: Bool) {
        recheck?.cancel()
        recheck = awaited ? Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.scan() }
        } : nil
    }

    /// T3 Code writes its process id beside its database. The start time tells a reused id apart.
    private nonisolated static func isRunning(_ t3: T3Store) -> Bool {
        struct Runtime: Decodable { let pid: Int32; let startedAt: String }
        let file = t3.database.deletingLastPathComponent().appendingPathComponent("server-runtime.json")
        guard let data = try? Data(contentsOf: file), let runtime = try? JSONDecoder().decode(Runtime.self, from: data),
              let started = try? Date(runtime.startedAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
              let process = AgentProcess.info(runtime.pid) else { return false }
        return process.start <= started.timeIntervalSince1970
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

    private static func liveness(of record: AgentRecord) -> Liveness {
        guard let pid = record.pid, let start = record.pidStart else { return .untracked }
        return AgentProcess.isRunning(pid: pid, start: start) ? .alive : .exited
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
