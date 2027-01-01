import CoreGraphics
import Testing
@testable import NotchedCore

private let t0 = ContinuousClock.now
private let geometry = NotchGeometry(
    screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    hardwareNotch: CGRect(x: 662, y: 950, width: 188, height: 32)
)
private let onNotch = CGPoint(x: 756, y: 970)
private let farAway = CGPoint(x: 100, y: 100)
private let gb = 1_073_741_824.0

private func secs(_ s: Double) -> Instant { t0.advanced(by: .seconds(s)) }

private func memory(used: Double = 12, _ pressure: MemoryUse.Pressure = .normal) -> MemoryUse {
    MemoryUse(total: 24 * gb, app: (used - 5) * gb, wired: 3 * gb, compressed: 2 * gb, swap: 0, pressure: pressure)
}

private func battery(_ charge: Double, _ source: Battery.Source = .battery) -> Battery {
    Battery(charge: charge, source: source, isCharging: false, minutesLeft: 90, cycles: 211, health: 0.93)
}

/// One efficiency and one performance core that have been busy for these many ticks out of `ticks`.
private func reading(ticks: UInt32, efficiency: UInt32 = 0, performance: UInt32 = 0, watts: Double? = 8,
                     diskIO: DiskIO? = nil, received: UInt32 = 0, sent: UInt32 = 0, details: SystemDetails? = nil,
                     battery: Battery? = nil) -> SystemReading {
    SystemReading(cores: [CoreTicks(kind: "Efficiency", busy: efficiency, idle: ticks - efficiency),
                          CoreTicks(kind: "Performance", busy: performance, idle: ticks - performance)],
                  memory: memory(), watts: watts, diskIO: diskIO,
                  traffic: ["en0": Traffic(received: received, sent: sent)],
                  battery: battery, details: details)
}

private func state(_ readings: (at: Double, SystemReading)...) -> NotchState {
    var s = NotchState(geometry: geometry, now: t0)
    for (at, r) in readings { s.reduce(.system(r), at: secs(at)) }
    return s
}

@Suite struct SystemRates {
    @Test func loadIsTheBusyShareSinceTheLastReading() {
        let s = state((0, reading(ticks: 1000, efficiency: 900, performance: 900)),
                      (1, reading(ticks: 1100, efficiency: 980, performance: 920)))
        #expect(s.system.cpu == 0.5)
        #expect(s.system.coreKinds.map(\.kind) == ["Efficiency", "Performance"])
        #expect(s.system.coreKinds.map(\.load) == [0.8, 0.2])
    }

    @Test func oneReadingIsNotARate() {
        let s = state((0, reading(ticks: 1000, efficiency: 500)))
        #expect(s.system.cpu == nil && s.system.download == nil)
        #expect(s.system.memory?.usedShare == 0.5 && s.system.watts == 8)
    }

    @Test func theKernelsCountersMayWrap() {
        func core(_ busy: UInt32, _ idle: UInt32) -> SystemReading { SystemReading(cores: [CoreTicks(kind: "", busy: busy, idle: idle)]) }
        let s = state((0, core(.max - 9, .max - 29)), (1, core(20, 30)))
        #expect(s.system.cpu == 30.0 / 90)
        #expect(s.system.coreKinds.isEmpty)
    }

    @Test func trafficCountsOnlyInterfacesSeenBothTimesAndNotReset() {
        var a = reading(ticks: 100, received: .max - 999, sent: 1_000), b = reading(ticks: 200, received: 3_000, sent: 2_000)
        a.traffic["en7"] = Traffic(received: 9_000, sent: 9_000)
        b.traffic["en7"] = Traffic(received: 10, sent: 10)
        b.traffic["en9"] = Traffic(received: 1_000_000, sent: 0)
        let s = state((0, a), (2, b))
        #expect(s.system.download == 2_000 && s.system.upload == 500 && s.system.traffic == 2_500)
    }

    @Test func aReadingRightAfterAnotherKeepsTheRates() {
        var s = state((0, reading(ticks: 100)), (5, reading(ticks: 600, efficiency: 250, performance: 250)))
        s.reduce(.system(reading(ticks: 601, efficiency: 251, performance: 251, watts: 30)), at: secs(5.01))
        #expect(s.system.cpu == 0.5 && s.system.watts == 30)
        s.reduce(.system(reading(ticks: 700, efficiency: 350, performance: 350)), at: secs(6))
        #expect(s.system.cpu == 1)
    }

    @Test func diskIORatesAndCounterReset() {
        let s = state((0, reading(ticks: 100, diskIO: DiskIO(read: 1_000_000, written: 500_000))),
                      (2, reading(ticks: 200, diskIO: DiskIO(read: 5_000_000, written: 1_500_000))))
        #expect(s.system.diskRead == 2_000_000 && s.system.diskWrite == 500_000 && s.system.diskThroughput == 2_500_000)
        #expect(s.system.quantity(2_500_000, for: .disk).text == "2.5 MB/s")
        #expect(s.system.history(of: .disk).peak == 2_500_000)

        let reset = state((0, reading(ticks: 100, diskIO: DiskIO(read: 5_000, written: 5_000))),
                          (2, reading(ticks: 200, diskIO: DiskIO(read: 100, written: 6_000))))
        #expect(reset.system.diskRead == nil && reset.system.diskWrite == nil && reset.system.diskThroughput == nil)
    }

    @Test func sleepIsNotAveragedIn() {
        var s = state((0, reading(ticks: 100, diskIO: DiskIO(read: 1_000, written: 1_000))),
                      (5, reading(ticks: 600, efficiency: 500, diskIO: DiskIO(read: 6_000, written: 2_000))))
        s.reduce(.system(reading(ticks: 700, efficiency: 600, diskIO: DiskIO(read: 9_000, written: 3_000))), at: secs(3_600))
        #expect(s.system.cpu == nil && s.system.diskThroughput == nil && s.system.traffic == nil)
        s.reduce(.system(reading(ticks: 800, efficiency: 700, diskIO: DiskIO(read: 14_000, written: 8_000))), at: secs(3_605))
        #expect(s.system.cpu == 0.5 && s.system.diskRead == 1_000 && s.system.diskWrite == 1_000)
    }
}

@Suite struct SystemHistories {
    private func watts(_ readings: (Double, Double)...) -> [Double?] {
        var s = NotchState(geometry: geometry, now: t0)
        for (at, w) in readings { s.reduce(.system(reading(ticks: 100, watts: w)), at: secs(at)) }
        return Array(s.system.history(of: .power).slots.suffix(4))
    }

    @Test func aSlotIsTheMeanOfItsReadings() {
        #expect(watts((0, 4), (1, 6), (2, 8), (5, 20)) == [nil, nil, 6, 20])
    }

    @Test func aSkippedSlotTakesTheReadingThatCoversIt() {
        #expect(watts((0, 4), (4.9, 6), (10.1, 9)) == [nil, 5, 9, 9])
    }

    @Test func sleepLeavesAGap() {
        #expect(watts((0, 4), (45, 9)) == [nil, nil, nil, 9])
        let slots = state((0, reading(ticks: 1)), (1_000, reading(ticks: 1))).system.history(of: .power).slots
        #expect(slots.count == SystemHistory.length && slots.compactMap(\.self) == [8])
    }

    @Test func aChartWithNoNaturalTopFitsItsPeak() {
        let idle = state((0, reading(ticks: 1, watts: 4))).system
        #expect(idle.chartTop(of: .power) == 10 && idle.chartTop(of: .disk) == 1_000_000 && idle.chartTop(of: .network) == 100_000 && idle.chartTop(of: .cpu) == 1)
        #expect(state((0, reading(ticks: 1, watts: 60)), (5, reading(ticks: 2, watts: 9))).system.chartTop(of: .power) == 60)
        #expect(state((0, reading(ticks: 1, diskIO: DiskIO(read: 0, written: 0))),
                      (5, reading(ticks: 2, diskIO: DiskIO(read: 10_000_000, written: 5_000_000)))).system.chartTop(of: .disk) == 3_000_000)
    }

    @Test func withoutAWattSensorPowerChartsTheBatteryCharge() {
        let s = state((0, reading(ticks: 1, watts: nil, battery: battery(0.7))),
                      (5, reading(ticks: 2, watts: nil, battery: battery(0.65))))
        #expect(s.system.powerUsesWatts == false)
        #expect(s.system.battery?.charge == 0.65)
        #expect(Array(s.system.history(of: .power).slots.suffix(1)) == [0.65])
        #expect(s.system.chartTop(of: .power) == 1)
        #expect(s.system.quantity(0.65, for: .power).text == "65%")
    }

    @Test func wattsAndChargeKeepSeparateHistories() {
        var s = state((0, reading(ticks: 1, watts: 8, battery: battery(0.7))),
                      (5, reading(ticks: 2, watts: nil, battery: battery(0.65))))
        #expect(s.system.powerUsesWatts == false && Array(s.system.history(of: .power).slots.suffix(1)) == [0.65])
        s.reduce(.system(reading(ticks: 3, watts: 9, battery: battery(0.64))), at: secs(10))
        #expect(s.system.powerUsesWatts && Array(s.system.history(of: .power).slots.suffix(1)) == [9])
        #expect(s.system.quantity(9, for: .power).text == "9.0 W")
    }
}

@Suite struct SystemProjections {
    @Test func powerNeedsASensorOrABattery() {
        #expect(StatusMetric.allCases == [.cpu, .memory, .disk, .network, .power])
        var s = state((0, reading(ticks: 1, watts: nil)))
        #expect(s.system.metrics == [.cpu, .memory, .disk, .network])
        s.reduce(.showMetric(.power), at: t0)
        #expect(s.system.metric == .cpu)
        s.reduce(.system(reading(ticks: 2, watts: nil, battery: battery(0.6))), at: secs(1))
        s.reduce(.showMetric(.power), at: t0)
        #expect(s.system.metric == .power && s.system.metrics == StatusMetric.allCases)
        s.reduce(.system(reading(ticks: 3, watts: nil, details: SystemDetails())), at: secs(2))
        #expect(s.system.metric == .cpu)
    }

    @Test func theDiskIsKeptBetweenItsRareReadings() {
        let disk = DiskUse(total: 1_000, available: 400)
        let s = state((0, reading(ticks: 1, details: SystemDetails(gpu: 0.1, disk: disk))),
                      (1, reading(ticks: 2, details: SystemDetails(gpu: 0.2))),
                      (2, reading(ticks: 3)))
        #expect(s.system.details == SystemDetails(gpu: 0.2, disk: disk))
        #expect(disk.usedShare == 0.6)
    }

    @Test func onlyWhatNeedsActingOnAsksForAttention() {
        func asks(_ details: SystemDetails = SystemDetails(), _ pressure: MemoryUse.Pressure = .normal,
                  power: Battery? = nil) -> [StatusMetric] {
            var r = reading(ticks: 1, details: details, battery: power)
            r.memory = memory(used: 12, pressure)
            let s = state((0, r)).system
            return StatusMetric.allCases.filter(s.needsAttention)
        }
        #expect(asks() == [])
        #expect(asks(SystemDetails(heat: .warm)) == [] && asks(SystemDetails(heat: .hot)) == [.cpu])
        #expect(asks(SystemDetails(), .high) == [] && asks(SystemDetails(), .critical) == [.memory])
        #expect(asks(power: battery(0.1)) == [.power])
        #expect(asks(power: battery(0.1, .adapter(watts: nil))) == [])
        #expect(asks(SystemDetails(disk: DiskUse(total: 1_000, available: 40))) == [.disk])
        #expect(asks(SystemDetails(disk: DiskUse(total: 1_000, available: 60))) == [])
    }
}

@Suite struct StatusPage {
    private func open(_ s: NotchState) -> NotchState {
        var s = s
        s.reduce(.pointerMoved(onNotch, dragging: false), at: t0)
        s.reduce(.pointerDown(onNotch), at: t0)
        return s
    }

    @Test func itIsAlwaysOfferedLastAndNeverOpensByItself() {
        var s = open(state((0, reading(ticks: 1))))
        #expect(s.page == .timer && s.pages == [.timer, .status])
        let timer = s.activeRect
        s.reduce(.showPage(.status), at: t0)
        #expect(s.page == .status && s.activeRect.height > timer.height)
        #expect(geometry.canvas.contains(s.activeRect))
        s.reduce(.pointerDown(farAway), at: t0)
        #expect(s.layout == .dormant && s.wings.isEmpty)
    }

    @Test func theMacIsReadEverySecondOnlyWhileThePageShows() {
        var s = open(state())
        #expect(s.statusPace == .background)
        s.reduce(.showPage(.status), at: t0)
        #expect(s.statusPace == .live)
        s.reduce(.showPage(.timer), at: t0)
        #expect(s.statusPace == .background)
        s.reduce(.showPage(.status), at: t0)
        s.reduce(.pointerDown(farAway), at: t0)
        #expect(s.statusPace == .background)
    }
}

@Suite struct Quantities {
    @Test(arguments: [
        (Quantity.percent(0.337), "34%"), (.percent(0.004), "0%"), (.percent(1), "100%"),
        (.watts(4.04), "4.0 W"), (.watts(9.96), "10 W"), (.watts(63.4), "63 W"), (.watts(0), "0 W"),
        (.memory(0), "0 MB"), (.memory(512 * 1_048_576), "512 MB"), (.memory(24 * gb), "24 GB"), (.memory(1.55 * gb), "1.6 GB"),
        (.storage(494.4e9), "494 GB"), (.storage(999.6e9), "1.0 TB"), (.storage(1.99e12), "2.0 TB"),
        (.rate(900), "0 KB/s"), (.rate(1_500), "1.5 KB/s"), (.rate(12.3e6), "12 MB/s"), (.rate(2.5e9), "2.5 GB/s"),
    ])
    func readAtAGlance(_ q: Quantity, _ text: String) { #expect(q.text == text) }

    @Test func durations() {
        #expect(Quantity.duration(minutes: 45) == "45m" && Quantity.duration(minutes: 139) == "2h 19m")
        #expect(Quantity.duration(minutes: 60) == "1h" && Quantity.duration(minutes: 120) == "2h")
    }
}
