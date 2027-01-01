import CoreGraphics
import Testing
@testable import NotchedCore

private let t0 = ContinuousClock.now
private let geometry = NotchGeometry(
    screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    hardwareNotch: CGRect(x: 662, y: 950, width: 188, height: 32)
)

private func secs(_ s: Double) -> Instant { t0.advanced(by: .seconds(s)) }

/// An open notch on the by-app view of `metric`.
private func browsing(_ metric: StatusMetric) -> NotchState {
    var s = NotchState(geometry: geometry, now: t0)
    s.reduce(.pointerDown(CGPoint(x: 756, y: 970)), at: t0)
    s.reduce(.showPage(.status), at: t0)
    s.reduce(.system(SystemReading(cores: [], watts: 5)), at: t0)
    s.reduce(.showMetric(metric), at: t0)
    s.reduce(.showUsage(true), at: t0)
    return s
}

private func processes(_ metric: StatusMetric, _ list: [ProcessUsage], cores: Int = 1) -> NotchEvent {
    .usage(UsageReading(metric: metric, processes: list, cores: cores))
}

@Suite struct AppUsageRanking {
    @Test func helpersCountAsTheirAppAndTheLargestLeads() {
        var s = browsing(.cpu)
        s.reduce(processes(.cpu, [ProcessUsage(pid: 1, app: "Browser", cpu: 10), ProcessUsage(pid: 2, app: "Browser", cpu: 4),
                                  ProcessUsage(pid: 3, app: "Editor", cpu: 100), ProcessUsage(pid: 4, app: "Idle", cpu: 7)], cores: 4), at: secs(1))
        #expect(s.system.usage?.rows == nil)
        s.reduce(processes(.cpu, [ProcessUsage(pid: 1, app: "Browser", cpu: 11), ProcessUsage(pid: 2, app: "Browser", cpu: 5),
                                  ProcessUsage(pid: 3, app: "Editor", cpu: 101), ProcessUsage(pid: 4, app: "Idle", cpu: 7),
                                  // started since the last look, so all its time is new
                                  ProcessUsage(pid: 5, app: "Compiler", cpu: 4)], cores: 4), at: secs(3))
        #expect(s.system.usage?.rows?.map(\.name) == ["Compiler", "Browser", "Editor"])
        #expect(s.system.usage?.rows?.map(\.value) == [0.5, 0.25, 0.125])
        #expect(s.system.usage?.rows?.map(\.processes) == [1, 2, 1])
    }

    @Test func aReusedPidAddsNothing() {
        var s = browsing(.power)
        s.reduce(processes(.power, [ProcessUsage(pid: 1, app: "A", energy: 50), ProcessUsage(pid: 2, app: "B", energy: 1)]), at: secs(1))
        s.reduce(processes(.power, [ProcessUsage(pid: 1, app: "A", energy: 2), ProcessUsage(pid: 2, app: "B", energy: 5)]), at: secs(3))
        #expect(s.system.usage?.rows?.map(\.name) == ["B"])
        #expect(s.system.usage?.rows?.first?.value == 2)
    }

    @Test func aConnectionClosingDoesNotHideTheOthers() {
        var s = browsing(.network)
        s.reduce(processes(.network, [ProcessUsage(pid: 1, app: "A", connections: [
            "big": Carried(received: 9_000_000, sent: 9_000), "small": Carried(received: 1_000, sent: 1_000),
        ])]), at: secs(1))
        s.reduce(processes(.network, [ProcessUsage(pid: 1, app: "A", connections: [
            "small": Carried(received: 5_000, sent: 2_000), "opened since": Carried(received: 2_000, sent: 1_000),
        ])]), at: secs(3))
        #expect(s.system.usage?.rows?.first?.value == 4_000 && s.system.usage?.rows?.first?.upload == 1_000)
    }

    @Test func memoryNeedsOnlyOneReading() {
        var s = browsing(.memory)
        s.reduce(processes(.memory, [ProcessUsage(pid: 1, app: "A", memory: 100), ProcessUsage(pid: 2, app: "B", memory: 40),
                                     ProcessUsage(pid: 3, app: "B", memory: 80)]), at: secs(1))
        #expect(s.system.usage?.rows?.map(\.name) == ["B", "A"])
        #expect(s.system.usage?.rows?.map(\.value) == [120, 100])
    }

    @Test func diskSumsReadAndWriteAndTracksWriteRate() {
        var s = browsing(.disk)
        s.reduce(processes(.disk, [
            ProcessUsage(pid: 1, app: "Xcode", diskRead: 1_000, diskWritten: 500),
            ProcessUsage(pid: 2, app: "Xcode", diskRead: 2_000, diskWritten: 1_000),
            ProcessUsage(pid: 3, app: "Reused", diskRead: 9_000, diskWritten: 9_000),
        ]), at: secs(1))
        #expect(s.system.usage?.rows == nil)
        s.reduce(processes(.disk, [
            ProcessUsage(pid: 1, app: "Xcode", diskRead: 5_000, diskWritten: 2_500),
            ProcessUsage(pid: 2, app: "Xcode", diskRead: 4_000, diskWritten: 3_000),
            ProcessUsage(pid: 3, app: "Reused", diskRead: 100, diskWritten: 100),
            ProcessUsage(pid: 4, app: "Indexer", diskRead: 1_000, diskWritten: 1_000),
        ]), at: secs(3))
        #expect(s.system.usage?.rows?.map(\.name) == ["Xcode", "Indexer"])
        #expect(s.system.usage?.rows?.first?.value == 5_000)
        #expect(s.system.usage?.rows?.first?.write == 2_000)
        #expect(s.system.usage?.rows?.first?.processes == 2)
        #expect(s.system.usage?.rows?.last?.value == 1_000 && s.system.usage?.rows?.last?.write == 500)
    }

    @Test func aLongGapKeepsTheRowsUntilThereIsANewRate() {
        var s = browsing(.cpu)
        s.reduce(processes(.cpu, [ProcessUsage(pid: 1, app: "A", cpu: 1)]), at: secs(1))
        s.reduce(processes(.cpu, [ProcessUsage(pid: 1, app: "A", cpu: 2)]), at: secs(3))
        #expect(s.system.usage?.rows?.map(\.value) == [0.5])
        // asleep or closed in between: an average over the hour says nothing about now
        s.reduce(processes(.cpu, [ProcessUsage(pid: 1, app: "A", cpu: 3_000)]), at: secs(3_600))
        #expect(s.system.usage?.rows?.map(\.value) == [0.5])
        s.reduce(processes(.cpu, [ProcessUsage(pid: 1, app: "A", cpu: 3_001)]), at: secs(3_604))
        #expect(s.system.usage?.rows?.map(\.value) == [0.25])
    }

    @Test func aLateReadingOfAnotherMetricDoesNotShow() {
        var s = browsing(.memory)
        s.reduce(processes(.cpu, [ProcessUsage(pid: 1, app: "A", cpu: 1)]), at: secs(1))
        #expect(s.system.usage?.rows == nil)
    }
}

/// Processes are read only while this says so.
@Suite struct AppUsageRequests {
    @Test func theStatusPageAsksForThePickedMetric() {
        var s = NotchState(geometry: geometry, now: t0)
        #expect(s.usageRequest == nil)
        s.reduce(.pointerDown(CGPoint(x: 756, y: 970)), at: t0)
        #expect(s.usageRequest == nil)
        s.reduce(.showPage(.status), at: t0)
        #expect(s.usageRequest == .cpu)
        s.reduce(.showMetric(.memory), at: t0)
        #expect(s.usageRequest == .memory && s.system.usage == nil)
    }

    @Test func leavingThePageOrTheNotchStops() {
        var s = browsing(.cpu)
        s.reduce(.showPage(.timer), at: t0)
        #expect(s.usageRequest == nil)
        s = browsing(.cpu)
        s.reduce(.pointerDown(CGPoint(x: 100, y: 100)), at: t0)
        #expect(s.usageRequest == nil)
    }

    @Test func theViewOpensOnWhatWasReadBefore() {
        var s = browsing(.memory)
        s.reduce(.showUsage(false), at: t0)
        s.reduce(processes(.memory, [ProcessUsage(pid: 1, app: "A", memory: 100)]), at: secs(1))
        #expect(s.system.usage == nil)
        s.reduce(.showUsage(true), at: secs(2))
        #expect(s.system.usage?.rows?.map(\.name) == ["A"])
        // another metric has its own rows, and the first ones are still there after it and after closing
        s.reduce(.showMetric(.network), at: secs(3))
        s.reduce(.showUsage(true), at: secs(3))
        #expect(s.system.usage?.metric == .network && s.system.usage?.rows == nil)
        s.reduce(.pointerDown(CGPoint(x: 100, y: 100)), at: secs(4))
        #expect(s.system.usage == nil)
        s.reduce(.pointerDown(CGPoint(x: 756, y: 970)), at: secs(5))
        s.reduce(.showPage(.status), at: secs(5))
        s.reduce(.showMetric(.memory), at: secs(5))
        s.reduce(.showUsage(true), at: secs(5))
        #expect(s.system.usage?.rows?.map(\.name) == ["A"])
    }
}

@Suite struct ProcessTools {
    @Test func psTimesMayPassAnHourAndADay() {
        let rows = ProcessText.ps("""
            409 180:41.90
             77 1-02:03:04.50
          nonsense
        """)
        #expect(rows.map(\.pid) == [409, 77])
        #expect(rows.map(\.cpu) == [10_841.9, 93_784.5])
    }

    @Test func topSizesCarryUnitsAndChangeMarks() {
        let rows = ProcessText.top("Processes: 2 total\n\nPID    MEM  \n409    1285M+\n0      81M\n12     8001K-\n13     2G\n")
        #expect(rows.map(\.pid) == [409, 0, 12, 13])
        #expect(rows.map(\.footprint) == [1_347_420_160, 84_934_656, 8_193_024, 2_147_483_648])
    }

    @Test func nettopNamesMayHoldDotsAndSpaces() {
        let rows = ProcessText.nettop("""
        ,bytes_in,bytes_out,
        Grok Bot.999,30,42,
        tcp4 10.0.0.2:51<->10.0.0.3:443,10,40,
        udp4 *:5353<->*:*,15,1,
        udp4 *:5353<->*:*,5,1,
        com.apple.WebKi.12,1,2,
        """)
        #expect(rows.map(\.pid) == [999, 12])
        #expect(rows.first?.connections == ["tcp4 10.0.0.2:51<->10.0.0.3:443": Carried(received: 10, sent: 40),
                                            "udp4 *:5353<->*:*": Carried(received: 20, sent: 2)])
    }

    @Test func aHelperBelongsToTheOutermostApp() {
        #expect(ProcessText.app(of: "/Applications/A B.app/Contents/Frameworks/A Helper.app/Contents/MacOS/A Helper") == "A B")
        #expect(ProcessText.app(of: "/opt/homebrew/bin/node") == "node")
        let terminal = "/Applications/Term.app/Contents/MacOS/Term"
        #expect(ProcessText.app(of: "/usr/bin/swift", responsible: terminal) == "Term")
        #expect(ProcessText.app(of: "/Applications/Opened.app/Contents/MacOS/Opened", responsible: terminal) == "Opened")
        #expect(ProcessText.app(of: "/usr/libexec/worker", responsible: "/opt/bin/daemon") == "daemon")
    }

    @Test(arguments: [
        ("/usr/libexec/syslogd", "macOS"),
        ("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", "macOS"),
        ("/System/Library/PrivateFrameworks/IMCore.framework/imagent.app/Contents/MacOS/imagent", "macOS"),
        ("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", "Finder"),
        ("/System/Applications/Notes.app/Contents/MacOS/Notes", "Notes"),
        ("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari", "Safari"),
        ("/usr/local/bin/tool", "tool"),
    ])
    func theMacsOwnProcessesAreOneRowAndItsAppsAreNot(path: String, name: String) {
        #expect(ProcessText.app(of: path) == name)
        // launched by one of them, a program is still itself
        #expect(ProcessText.app(of: "/opt/bin/tool", responsible: "/usr/libexec/syslogd") == "tool")
    }
}
