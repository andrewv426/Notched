import CoreServices
import Darwin
import Foundation
import NotchedCore

/// Reads who is using one metric. No permission, helper or root: the kernel for this user's
/// processes, `ps`, `top` and `nettop` for everyone's, and Spotlight for the size of apps.
actor AppUsageReader {
    private typealias Responsible = @convention(c) (pid_t) -> pid_t

    /// The app macOS itself holds answerable for a process, such as Safari for a WebKit helper in a
    /// system framework. Not a public call, so it is looked up, and a macOS without it falls back to
    /// the program's own path.
    private static let responsible: Responsible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Responsible.self) }

    /// Other users' footprints, macOS's own among them, and when `top` gave them.
    private var others: (footprints: [ProcessUsage], at: Instant)?

    /// `top` costs most of a second of processor time, and what it alone can see changes slowly.
    private static let othersInterval: Duration = .seconds(60)

    func read(_ metric: StatusMetric) async -> UsageReading {
        let content: UsageReading.Content = switch metric {
        case .cpu: .processes(await processorTimes())
        case .memory: .processes(await footprints())
        case .power: .processes(Self.pids().compactMap(energy))
        case .network: .processes(await traffic())
        case .storage: .apps(Self.installed())
        }
        return UsageReading(metric: metric, content: content, cores: ProcessInfo.processInfo.activeProcessorCount)
    }

    private func processorTimes() async -> [ProcessUsage] {
        ProcessText.ps(await Self.output("/bin/ps", "-Axo", "pid=,time=")).compactMap { row in
            Self.app(of: row.pid).map { ProcessUsage(pid: row.pid, app: $0, cpu: row.cpu) }
        }
    }

    /// Footprints, the figure Activity Monitor calls Memory. The kernel gives an app its own user's;
    /// the rest come from `top`, once a minute.
    private func footprints() async -> [ProcessUsage] {
        let own = Self.pids().compactMap { pid in
            Self.rusage(pid).flatMap { usage in
                Self.app(of: pid).map { ProcessUsage(pid: pid, app: $0, memory: Double(usage.ri_phys_footprint)) }
            }
        }
        let mine = Set(own.map(\.pid))
        if others.map({ $0.at.duration(to: .now) >= Self.othersInterval }) ?? true {
            let all = ProcessText.top(await Self.output("/usr/bin/top", "-l", "1", "-stats", "pid,mem"))
            // cut short when the page is left
            guard !Task.isCancelled, !all.isEmpty else { return own }
            others = (all.filter { !mine.contains($0.pid) }.compactMap { row in
                Self.app(of: row.pid).map { ProcessUsage(pid: row.pid, app: $0, memory: row.footprint) }
            }, .now)
        }
        // one that has quit since, or whose pid is now one of this user's
        return own + (others?.footprints ?? []).filter { !mine.contains($0.pid) && Self.app(of: $0.pid) == $0.app }
    }

    /// Nil for another user's process. A virtual machine counts no energy.
    private func energy(_ pid: Int32) -> ProcessUsage? {
        guard let usage = Self.rusage(pid), let app = Self.app(of: pid) else { return nil }
        return ProcessUsage(pid: pid, app: app, energy: Double(usage.ri_energy_nj) / 1e9)
    }

    /// Traffic off this Mac only: `external` leaves out loopback. `nettop` can measure a
    /// rate itself (`-d`), but spends a whole core doing it.
    private func traffic() async -> [ProcessUsage] {
        ProcessText.nettop(await Self.output("/usr/bin/nettop", "-L", "1", "-x", "-n", "-t", "external", "-J", "bytes_in,bytes_out")).compactMap { row in
            Self.app(of: row.pid).map { ProcessUsage(pid: row.pid, app: $0, connections: row.connections) }
        }
    }

    /// Apps in the Applications folders, one folder deep. Only the bundles: an app's data is behind
    /// a permission this app does not ask for.
    private static func installed() -> [InstalledApp] {
        let files = FileManager.default
        let folders = ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        return folders.flatMap { folder in
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { name in
                let item = MDItemCreate(nil, "\(folder)/\(name)" as CFString)
                let size = item.flatMap { MDItemCopyAttribute($0, "kMDItemPhysicalSize" as CFString) as? Double }
                return InstalledApp(name: String(name.dropLast(4)), bytes: size)
            }
        }
    }

    /// Nil once the process has quit.
    private static func app(of pid: Int32) -> String? {
        if pid == 0 { return ProcessText.system } // the kernel has no path
        guard let path = path(pid) else { return nil }
        let owner = responsible.map { $0(pid) }.flatMap { $0 > 0 && $0 != pid ? $0 : nil }
        return ProcessText.app(of: path, responsible: owner.flatMap(Self.path))
    }

    private static func path(_ pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    private static func pids() -> [Int32] {
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        return pids.prefix(max(Int(count), 0)).filter { $0 > 0 }
    }

    private static func rusage(_ pid: Int32) -> rusage_info_v6? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        return result == 0 ? info : nil
    }

    private static func output(_ tool: String, _ arguments: String...) async -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        // ps and top write figures with the locale's decimal mark
        process.environment = ["LC_ALL": "C"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        // leaving the view ends the tool too, or the next one would wait for it
        let data = await withTaskCancellationHandler {
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()
            return data
        } onCancel: {
            process.terminate()
        }
        return String(decoding: data, as: UTF8.self)
    }
}
