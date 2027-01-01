import Darwin
import Foundation
import IOKit
import IOKit.ps
import NotchedCore

/// Reads the Mac's counters and levels from the kernel, IOKit and the file system. Everything here
/// is open to any app: no permission, no helper, no root. An actor, so the slow parts stay off the
/// main thread.
actor SystemReader {
    private let host = mach_host_self()
    private let coreKinds = SystemReader.readCoreKinds()
    private let sensor = PowerSensor()
    private var diskReadAt: Instant?

    /// Finding the space macOS could free takes some 50 ms and changes slowly.
    private static let diskInterval: Duration = .seconds(30)

    deinit { mach_port_deallocate(mach_task_self_, host) }

    func read(detailed: Bool) -> SystemReading {
        let battery = Self.battery()
        return SystemReading(cores: cores(), memory: memory(), watts: sensor?.watts(), diskIO: diskIO(),
                             traffic: Self.traffic(), battery: battery, details: detailed ? details() : nil)
    }

    // MARK: Processor

    private func cores() -> [CoreTicks] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var size: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &size) == KERN_SUCCESS, let info else { return [] }
        let states = Array(UnsafeBufferPointer(start: info, count: Int(size)))
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(size) * MemoryLayout<integer_t>.stride))
        return (0..<Int(count)).map { core in
            func ticks(_ state: Int32) -> UInt32 { UInt32(bitPattern: states[core * Int(CPU_STATE_MAX) + Int(state)]) }
            return CoreTicks(kind: coreKinds[core] ?? "",
                             busy: ticks(CPU_STATE_USER) &+ ticks(CPU_STATE_SYSTEM) &+ ticks(CPU_STATE_NICE),
                             idle: ticks(CPU_STATE_IDLE))
        }
    }

    /// By logical core, from the device tree. Empty where macOS does not say, such as in a VM.
    private static func readCoreKinds() -> [Int: String] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [:] }
        defer { IOObjectRelease(cpus) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &children) == KERN_SUCCESS else { return [:] }
        var kinds: [Int: String] = [:]
        forEach(in: children) { cpu in
            guard let id = property("logical-cpu-id", of: cpu) as? Int,
                  let type = property("cluster-type", of: cpu) as? Data, let letter = type.first else { return }
            switch Character(UnicodeScalar(letter)) {
            case "E": kinds[id] = "Efficiency"
            case "P": kinds[id] = "Performance"
            case let other: kinds[id] = "\(other) cores"
            }
        }
        return kinds
    }

    private func gpu() -> Double? {
        var services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &services) == KERN_SUCCESS else { return nil }
        var busiest: Double?
        Self.forEach(in: services) { gpu in
            let statistics = Self.property("PerformanceStatistics", of: gpu) as? [String: Any]
            if let percent = statistics?["Device Utilization %"] as? Double { busiest = max(busiest ?? 0, percent / 100) }
        }
        return busiest
    }

    // MARK: Memory

    private func memory() -> MemoryUse? {
        var pages = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &pages) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(host, HOST_VM_INFO64, $0, &size) }
        }
        guard result == KERN_SUCCESS, let pressure = Self.sysctl("kern.memorystatus_vm_pressure_level", Int32(0)),
              let swap = Self.sysctl("vm.swapusage", xsw_usage()) else { return nil }
        let page = Double(getpagesize())
        return MemoryUse(total: Double(ProcessInfo.processInfo.physicalMemory),
                         app: max(Double(pages.internal_page_count) - Double(pages.purgeable_count), 0) * page,
                         wired: Double(pages.wire_count) * page, compressed: Double(pages.compressor_page_count) * page,
                         swap: Double(swap.xsu_used), pressure: MemoryUse.Pressure(rawValue: Int(pressure)) ?? .normal)
    }

    private static func sysctl<Value: BitwiseCopyable>(_ name: String, _ zero: Value) -> Value? {
        var value = zero, size = MemoryLayout<Value>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }

    // MARK: Disk

    private func diskIO() -> DiskIO? {
        var services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &services) == KERN_SUCCESS else { return nil }
        var totalRead: UInt64 = 0, totalWritten: UInt64 = 0, found = false
        Self.forEach(in: services) { driver in
            guard let statistics = Self.property("Statistics", of: driver) as? [String: Any] else { return }
            if let read = (statistics["Bytes (Read)"] as? NSNumber)?.uint64Value {
                totalRead &+= read
                found = true
            }
            if let written = (statistics["Bytes (Write)"] as? NSNumber)?.uint64Value {
                totalWritten &+= written
                found = true
            }
        }
        return found ? DiskIO(read: totalRead, written: totalWritten) : nil
    }

    // MARK: Network

    /// Wi-Fi, Ethernet and tethering, which are all `en`. Traffic through a VPN or a virtual machine
    /// also passes one of these, so counting those interfaces too would count it twice.
    private static func traffic() -> [String: Traffic] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [:] }
        defer { freeifaddrs(first) }
        var found: [String: Traffic] = [:]
        for interface in sequence(first: first, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en"), interface.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = interface.ifa_data else { continue }
            let counters = data.load(as: if_data.self)
            found[name] = Traffic(received: counters.ifi_ibytes, sent: counters.ifi_obytes)
        }
        return found
    }

    // MARK: Details

    private func details() -> SystemDetails {
        let heat = SystemDetails.Heat(rawValue: ProcessInfo.processInfo.thermalState.rawValue) ?? .normal
        return SystemDetails(gpu: gpu(), heat: heat, disk: disk())
    }

    /// Nil when it was read moments ago.
    private func disk() -> DiskUse? {
        let now = Instant.now
        if let diskReadAt, diskReadAt.duration(to: now) < Self.diskInterval { return nil }
        // a new URL each time: a URL caches the values it has read
        let values = try? URL(filePath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        guard let total = values?.volumeTotalCapacity, let available = values?.volumeAvailableCapacityForImportantUsage else { return nil }
        diskReadAt = now
        return DiskUse(total: Double(total), available: Double(available))
    }

    private static func battery() -> Battery? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let all = sources.compactMap { IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any] }
        // the list also has any UPS on a USB port
        guard let source = all.first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }),
              let now = source[kIOPSCurrentCapacityKey] as? Double, let full = source[kIOPSMaxCapacityKey] as? Double, full > 0 else {
            return nil
        }
        let isCharging = source[kIOPSIsChargingKey] as? Bool ?? false
        let isPluggedIn = source[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
        let minutes = source[isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int

        let gauge = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        defer { if gauge != 0 { IOObjectRelease(gauge) } }
        let data = property("BatteryData", of: gauge) as? [String: Any]
        let holds = (property("NominalChargeCapacity", of: gauge) ?? data?["NominalChargeCapacity"]) as? Double
        let designed = (property("DesignCapacity", of: gauge) ?? data?["DesignCapacity"]) as? Double
        var health: Double?
        // system settings rounds down and never shows more than 100
        if let holds, let designed, designed > 0 { health = min((holds / designed * 100).rounded(.down) / 100, 1) }
        return Battery(charge: now / full, source: isPluggedIn ? .adapter(watts: adapter?[kIOPSPowerAdapterWattsKey] as? Int) : .battery,
                       isCharging: isCharging, minutesLeft: minutes.flatMap { $0 > 0 ? $0 : nil },
                       cycles: property("CycleCount", of: gauge) as? Int, health: health)
    }

    // MARK: IOKit

    private static func property(_ name: String, of entry: io_registry_entry_t) -> Any? {
        guard entry != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func forEach(in iterator: io_iterator_t, _ body: (io_registry_entry_t) -> Void) {
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            body(entry)
            IOObjectRelease(entry)
        }
    }
}
