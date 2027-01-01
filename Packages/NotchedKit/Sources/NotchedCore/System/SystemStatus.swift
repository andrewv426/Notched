/// What the Status page can show, in display order.
public enum StatusMetric: CaseIterable, Hashable, Sendable {
    case cpu, memory, disk, network, power
}

/// How often the shell reads the Mac.
public enum StatusPace: Equatable, Sendable {
    /// Closed, or on another page: only what the charts need, a few times a minute.
    case background
    /// The Status page shows: everything, every second.
    case live

    public var interval: Duration { self == .live ? .seconds(1) : SystemHistory.slot }
}

/// The last five minutes of one value, in slots of five seconds, each the mean of its readings.
public struct SystemHistory: Equatable, Sendable {
    public static let slot: Duration = .seconds(5)
    public static let length = 60

    /// Oldest first, from slot `first`; the last one is now. Nil where nobody measured, such as while the Mac slept.
    public private(set) var slots: [Double?] = Array(repeating: nil, count: length)
    private var current = 0
    private var readings = 0

    /// Slots are numbered from launch, the same for every metric.
    public var first: Int { current - Self.length + 1 }

    /// Nil while nothing is measured.
    public var peak: Double? { slots.compactMap(\.self).max() }

    /// `bridging`: the value also speaks for any slot passed since the reading before it.
    mutating func record(_ value: Double?, in slot: Int, bridging: Bool) {
        let passed = min(max(slot - current, 0), Self.length)
        if passed > 0 {
            slots.removeFirst(passed)
            slots += Array(repeating: bridging ? value : nil, count: passed)
            current = slot
            readings = 0
        }
        guard let value else { return }
        let last = Self.length - 1
        slots[last] = ((slots[last] ?? 0) * Double(readings) + value) / Double(readings + 1)
        readings += 1
    }
}

/// The Mac's part of `NotchState`: the last reading as rates and levels, and five minutes of history.
/// The mutators are internal; only `NotchState.reduce` calls them.
public struct SystemStatus: Equatable, Sendable {
    public struct CoreLoad: Equatable, Sendable {
        public let kind: String
        /// 0 to 1.
        public let load: Double
    }

    /// The metric whose chart and details show.
    public private(set) var metric: StatusMetric = .cpu
    /// 0 to 1 over all cores. Nil until two readings have been taken.
    public private(set) var cpu: Double?
    /// The same for each kind of core. Empty when the Mac has only one kind.
    public private(set) var coreKinds: [CoreLoad] = []
    public private(set) var memory: MemoryUse?
    public private(set) var watts: Double?
    /// Bytes per second.
    public private(set) var diskRead: Double?
    public private(set) var diskWrite: Double?
    /// Bytes per second.
    public private(set) var download: Double?
    public private(set) var upload: Double?
    public private(set) var battery: Battery?
    public private(set) var details = SystemDetails()
    /// Whether the by-app view of the picked metric shows.
    private var showsUsage = false
    /// The last board of each metric that has been read. Kept, so the view opens on figures.
    private var boards: [StatusMetric: AppUsageBoard] = [:]

    /// Whether Power's figure and history are watts. Without a watt sensor they are the battery's charge.
    public var powerUsesWatts: Bool { watts != nil || battery == nil }

    private struct Sample: Equatable {
        let reading: SystemReading
        let at: Instant
    }

    private var histories: [StatusMetric: SystemHistory] = [:]
    /// The battery's charge, kept beside Power's watts so falling back never mixes units in one chart.
    private var chargeHistory = SystemHistory()
    private var last: Sample?
    private let started: Instant

    /// Two readings closer than this are too few ticks apart for a rate, and further apart they say
    /// nothing about now: the Mac slept in between.
    static let measurable: ClosedRange<Duration> = .milliseconds(500) ... .seconds(30)

    init(now: Instant) { started = now }

    // MARK: Changes, called only by `NotchState.reduce`

    mutating func show(_ metric: StatusMetric) {
        guard metrics.contains(metric), metric != self.metric else { return }
        self.metric = metric
        showsUsage = false
    }

    mutating func showUsage(_ shows: Bool) { showsUsage = shows }

    mutating func report(_ reading: UsageReading, at now: Instant) {
        boards[reading.metric, default: AppUsageBoard(metric: reading.metric)].report(reading, at: now)
    }

    mutating func report(_ reading: SystemReading, at now: Instant) {
        let gap = last.map { $0.at.duration(to: now) }
        let follows = gap.map { $0 <= Self.measurable.upperBound } ?? false
        if let last, let gap, follows {
            if gap >= Self.measurable.lowerBound {
                measure(from: last.reading, to: reading, over: gap.seconds)
                self.last = Sample(reading: reading, at: now)
            }
        } else {
            (cpu, coreKinds, diskRead, diskWrite, download, upload) = (nil, [], nil, nil, nil, nil)
            last = Sample(reading: reading, at: now)
        }
        memory = reading.memory
        watts = reading.watts
        battery = reading.battery
        if let new = reading.details {
            let disk = new.disk ?? details.disk
            details = new
            details.disk = disk
        }
        if !metrics.contains(metric) {
            metric = .cpu
            showsUsage = false
        }
        let slot = Int(started.duration(to: now).seconds / SystemHistory.slot.seconds)
        let values: [StatusMetric: Double?] = [.cpu: cpu, .memory: memory?.usedShare, .disk: diskThroughput, .network: traffic, .power: watts]
        for (metric, value) in values {
            histories[metric, default: SystemHistory()].record(value, in: slot, bridging: follows)
        }
        chargeHistory.record(battery?.charge, in: slot, bridging: follows)
    }

    private mutating func measure(from old: SystemReading, to new: SystemReading, over seconds: Double) {
        var kinds: [(kind: String, busy: Double, total: Double)] = []
        for (a, b) in zip(old.cores, new.cores) {
            let busy = Double(b.busy &- a.busy), total = busy + Double(b.idle &- a.idle)
            if let i = kinds.firstIndex(where: { $0.kind == b.kind }) {
                kinds[i].busy += busy
                kinds[i].total += total
            } else {
                kinds.append((b.kind, busy, total))
            }
        }
        let total = kinds.reduce(0) { $0 + $1.total }
        cpu = total > 0 ? kinds.reduce(0) { $0 + $1.busy } / total : nil
        coreKinds = kinds.count < 2 ? [] : kinds.map { CoreLoad(kind: $0.kind, load: $0.total > 0 ? $0.busy / $0.total : 0) }

        if let a = old.diskIO, let b = new.diskIO, b.read >= a.read, b.written >= a.written {
            diskRead = Double(b.read - a.read) / seconds
            diskWrite = Double(b.written - a.written) / seconds
        } else {
            (diskRead, diskWrite) = (nil, nil)
        }

        var received = 0.0, sent = 0.0
        for (name, b) in new.traffic {
            guard let a = old.traffic[name] else { continue }
            let down = b.received &- a.received, up = b.sent &- a.sent
            // over half the range forward is a counter that went back: the interface was reset
            guard max(down, up) <= .max / 2 else { continue }
            received += Double(down)
            sent += Double(up)
        }
        download = received / seconds
        upload = sent / seconds
    }

    // MARK: Projections

    /// The metrics this Mac has. Power needs a sensor or a battery.
    public var metrics: [StatusMetric] {
        StatusMetric.allCases.filter { $0 != .power || watts != nil || battery != nil }
    }

    /// Who is using the picked metric, while that view shows.
    public var usage: AppUsageBoard? {
        showsUsage ? boards[metric] ?? AppUsageBoard(metric: metric) : nil
    }

    /// Read and write together, in bytes per second.
    public var diskThroughput: Double? {
        if let diskRead, let diskWrite { diskRead + diskWrite } else { nil }
    }

    /// Down and up together, in bytes per second.
    public var traffic: Double? {
        if let download, let upload { download + upload } else { nil }
    }

    public func history(of metric: StatusMetric) -> SystemHistory {
        metric == .power && !powerUsesWatts ? chargeHistory : histories[metric] ?? SystemHistory()
    }

    /// A value from the metric's history, with the unit the figure uses.
    public func quantity(_ value: Double, for metric: StatusMetric) -> Quantity {
        switch metric {
        case .cpu, .memory: .percent(value)
        case .disk, .network: .rate(value)
        case .power: powerUsesWatts ? .watts(value) : .percent(value)
        }
    }

    /// What a full bar stands for. Shares fill it at 100%. Watts, disk and traffic have no natural top,
    /// so theirs is the highest bar, with a floor that keeps an idle Mac from looking busy.
    public func chartTop(of metric: StatusMetric) -> Double {
        switch metric {
        case .cpu, .memory: 1
        case .disk: max(history(of: .disk).peak ?? 0, 1_000_000)
        case .network: max(history(of: .network).peak ?? 0, 100_000)
        case .power: powerUsesWatts ? max(history(of: .power).peak ?? 0, 10) : 1
        }
    }

    /// Whether the metric is something to act on: the only time it is drawn in the accent.
    public func needsAttention(_ metric: StatusMetric) -> Bool {
        switch metric {
        case .cpu: details.heat >= .hot
        case .memory: memory?.pressure == .critical
        case .disk: details.disk.map { $0.available < $0.total * 0.05 } ?? false
        case .network: false
        case .power: battery.map { $0.source == .battery && $0.charge <= 0.1 } ?? false
        }
    }
}
