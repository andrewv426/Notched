/// One process at one look, filed under the app it works for. The counters only grow. Anything macOS
/// keeps from apps, or that was not asked for, is nil.
public struct ProcessUsage: Equatable, Sendable {
    public let pid: Int32
    public let app: String
    /// Seconds of processor time since it started.
    public var cpu: Double?
    /// Footprint now, in bytes.
    public var memory: Double?
    /// Joules of processor energy since it started.
    public var energy: Double?
    /// Bytes over the network, down and up.
    public var received: Double?
    public var sent: Double?

    public init(pid: Int32, app: String, cpu: Double? = nil, memory: Double? = nil,
                energy: Double? = nil, received: Double? = nil, sent: Double? = nil) {
        self.pid = pid
        self.app = app
        self.cpu = cpu
        self.memory = memory
        self.energy = energy
        self.received = received
        self.sent = sent
    }
}

/// An app on disk. `bytes` is nil when Spotlight has not sized it.
public struct InstalledApp: Equatable, Sendable {
    public let name: String
    public let bytes: Double?

    public init(name: String, bytes: Double?) {
        self.name = name
        self.bytes = bytes
    }
}

/// One look at who uses a metric.
public struct UsageReading: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case processes([ProcessUsage])
        case apps([InstalledApp])
    }

    public let metric: StatusMetric
    public let content: Content
    /// Logical cores, to state processor time as a share of the whole Mac.
    public let cores: Int

    public init(metric: StatusMetric, content: Content, cores: Int = 1) {
        self.metric = metric
        self.content = content
        self.cores = cores
    }
}

/// One app's use of the metric, in the metric's unit: a share of all cores, bytes, watts, bytes a second.
public struct AppUsage: Equatable, Identifiable, Sendable {
    public let name: String
    public internal(set) var value: Double
    /// Network only: `value` is down and up together, this is the up part.
    public internal(set) var upload: Double = 0
    public internal(set) var processes = 1

    public var id: String { name }
}

/// The by-app view of one metric. It exists only while the view shows, which is what keeps the shell
/// from reading processes at any other time.
public struct AppUsageBoard: Equatable, Sendable {
    public let metric: StatusMetric
    /// Largest first. Nil until there is something to say: rates need two readings.
    public private(set) var rows: [AppUsage]?
    /// Apps on disk whose size is unknown, and so are not listed.
    public private(set) var unsized = 0

    private var last: (processes: [Int32: ProcessUsage], at: Instant)?

    public static func == (a: AppUsageBoard, b: AppUsageBoard) -> Bool {
        a.metric == b.metric && a.rows == b.rows && a.unsized == b.unsized && a.last?.at == b.last?.at
    }

    init(metric: StatusMetric) { self.metric = metric }

    mutating func report(_ reading: UsageReading, at now: Instant) {
        guard reading.metric == metric else { return }
        switch reading.content {
        case .apps(let apps):
            unsized = apps.count { $0.bytes == nil }
            rows = Self.ranked(apps.compactMap { app in app.bytes.map { AppUsage(name: app.name, value: $0) } })
        case .processes(let processes):
            var seconds: Double?
            if let last {
                let gap = last.at.duration(to: now)
                // too close for a rate: keep the older reading and wait for the next
                if metric != .memory, gap < SystemStatus.measurable.lowerBound { return }
                if SystemStatus.measurable.contains(gap) { seconds = gap.seconds }
            }
            let before = last?.processes ?? [:]
            last = (Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { _, new in new }), now)
            // with nothing to compare against, every process would look new
            guard metric == .memory || (seconds != nil && !before.isEmpty) else {
                rows = nil
                return
            }
            var apps: [String: AppUsage] = [:]
            for process in processes {
                guard let use = use(of: process, after: before[process.pid], over: seconds ?? 1, cores: reading.cores) else { continue }
                if var app = apps[process.app] {
                    app.value += use.value
                    app.upload += use.upload
                    app.processes += 1
                    apps[process.app] = app
                } else {
                    apps[process.app] = use
                }
            }
            rows = Self.ranked(Array(apps.values))
        }
    }

    /// Nil when this process has nothing to add.
    private func use(of process: ProcessUsage, after old: ProcessUsage?, over seconds: Double, cores: Int) -> AppUsage? {
        // a process that was not there last time did all of its counting since; a counter that went
        // back belongs to another process with the same pid
        func grown(_ counter: KeyPath<ProcessUsage, Double?>) -> Double? {
            guard let new = process[keyPath: counter] else { return nil }
            guard let old, let was = old[keyPath: counter] else { return new }
            return new >= was ? new - was : nil
        }
        switch metric {
        case .cpu:
            return grown(\.cpu).map { AppUsage(name: process.app, value: $0 / seconds / Double(max(cores, 1))) }
        case .memory:
            return process.memory.map { AppUsage(name: process.app, value: $0) }
        case .power:
            return grown(\.energy).map { AppUsage(name: process.app, value: $0 / seconds) }
        case .network:
            // a process is listed only while it has connections, so one that is new here may have
            // counted long before now
            guard old != nil, let down = grown(\.received), let up = grown(\.sent) else { return nil }
            return AppUsage(name: process.app, value: (down + up) / seconds, upload: up / seconds)
        case .storage:
            return nil
        }
    }

    /// Ties and idle apps: by name, so rows do not swap places; nothing that would print as zero.
    private static func ranked(_ apps: [AppUsage]) -> [AppUsage] {
        apps.filter { $0.value > 0 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.name < $1.name }
    }
}
