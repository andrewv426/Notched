/// One look at the Mac, as raw as it was read: counters that only grow, and levels. `SystemStatus`
/// turns two of these into rates. Anything this Mac does not have (a battery, a power sensor, a GPU
/// counter in a virtual machine) is nil and simply not shown.
public struct SystemReading: Equatable, Sendable {
    public var cores: [CoreTicks]
    public var memory: MemoryUse?
    /// What the whole Mac draws right now.
    public var watts: Double?
    /// Cumulative bytes read and written across block storage since boot.
    public var diskIO: DiskIO?
    /// By interface, so one that comes or goes does not look like traffic.
    public var traffic: [String: Traffic]
    /// Read every time: it is cheap, and the Power figure falls back to it when the Mac has no watt sensor.
    public var battery: Battery?
    /// Read only while the Status page shows, because parts of it are slow.
    public var details: SystemDetails?

    public init(cores: [CoreTicks], memory: MemoryUse? = nil, watts: Double? = nil, diskIO: DiskIO? = nil,
                traffic: [String: Traffic] = [:], battery: Battery? = nil, details: SystemDetails? = nil) {
        self.cores = cores
        self.memory = memory
        self.watts = watts
        self.diskIO = diskIO
        self.traffic = traffic
        self.details = details
        self.battery = battery
    }
}

/// A core's time since boot, in the kernel's ticks. The kernel's counters are 32 bits wide and wrap.
public struct CoreTicks: Equatable, Sendable {
    /// The kind of core, as macOS names it: "Performance", "Efficiency".
    public let kind: String
    public let busy: UInt32
    public let idle: UInt32

    public init(kind: String, busy: UInt32, idle: UInt32) {
        self.kind = kind
        self.busy = busy
        self.idle = idle
    }
}

/// In bytes. `used` is app + wired + compressed, the sum Activity Monitor calls Memory Used.
public struct MemoryUse: Equatable, Sendable {
    public enum Pressure: Int, Sendable { case normal = 1, high = 2, critical = 4 }

    public let total: Double
    public let app: Double
    public let wired: Double
    public let compressed: Double
    public let swap: Double
    public let pressure: Pressure

    public init(total: Double, app: Double, wired: Double, compressed: Double, swap: Double, pressure: Pressure) {
        self.total = total
        self.app = app
        self.wired = wired
        self.compressed = compressed
        self.swap = swap
        self.pressure = pressure
    }

    public var used: Double { app + wired + compressed }
    public var usedShare: Double { used / total }
}

/// Cumulative bytes read from and written to block storage since boot.
public struct DiskIO: Equatable, Sendable {
    public let read: UInt64
    public let written: UInt64

    public init(read: UInt64, written: UInt64) {
        self.read = read
        self.written = written
    }
}

/// Bytes through one network interface since it came up. macOS gives apps only the low 32 bits, so
/// these wrap every 4 GB.
public struct Traffic: Equatable, Sendable {
    public let received: UInt32
    public let sent: UInt32

    public init(received: UInt32, sent: UInt32) {
        self.received = received
        self.sent = sent
    }
}

public struct SystemDetails: Equatable, Sendable {
    public enum Heat: Int, Comparable, Sendable {
        case normal, warm, hot, critical

        public static func < (a: Heat, b: Heat) -> Bool { a.rawValue < b.rawValue }
    }

    /// 0 to 1.
    public var gpu: Double?
    public var heat: Heat
    /// Nil when it was not read this time, which is most times: it is slow and barely changes.
    public var disk: DiskUse?

    public init(gpu: Double? = nil, heat: Heat = .normal, disk: DiskUse? = nil) {
        self.gpu = gpu
        self.heat = heat
        self.disk = disk
    }
}

public struct Battery: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case battery
        /// What the adapter can deliver, if it says.
        case adapter(watts: Int?)
    }

    /// 0 to 1.
    public let charge: Double
    public let source: Source
    /// An adapter does not always charge: macOS holds at 80%, or it is too weak.
    public let isCharging: Bool
    /// Until empty on battery, until full while charging. Nil while macOS is still working it out.
    public let minutesLeft: Int?
    public let cycles: Int?
    /// What a full charge holds now against when the battery was new, 0 to 1.
    public let health: Double?

    public init(charge: Double, source: Source, isCharging: Bool, minutesLeft: Int?, cycles: Int?, health: Double?) {
        self.charge = charge
        self.source = source
        self.isCharging = isCharging
        self.minutesLeft = minutesLeft
        self.cycles = cycles
        self.health = health
    }
}

/// The startup disk, in bytes. `available` counts what macOS can purge, as Finder does.
public struct DiskUse: Equatable, Sendable {
    public let total: Double
    public let available: Double

    public init(total: Double, available: Double) {
        self.total = total
        self.available = available
    }

    public var used: Double { max(total - available, 0) }
    public var usedShare: Double { total > 0 ? used / total : 0 }
}
