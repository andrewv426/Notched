/// A figure and its unit, kept apart so the page can set them in different sizes. One decimal below
/// ten, none above: two digits are all a glance takes in.
public struct Quantity: Equatable, Sendable {
    public let value: String
    public let unit: String

    private init(_ number: Double, _ unit: String) {
        let tenths = (number * 10).rounded() / 10
        value = tenths > 0 && tenths < 10 ? "\(tenths)" : "\(Int(number.rounded()))"
        self.unit = unit
    }

    private init(whole number: Double, _ unit: String) {
        value = "\(Int(number.rounded()))"
        self.unit = unit
    }

    public var text: String { unit == "%" ? value + unit : "\(value) \(unit)" }

    /// `share` from 0 to 1.
    public static func percent(_ share: Double) -> Quantity { Quantity(whole: share * 100, "%") }

    public static func watts(_ watts: Double) -> Quantity { Quantity(watts, "W") }

    /// One app's share, where small differences are the point.
    public static func share(_ share: Double) -> Quantity { Quantity(share * 100, "%") }

    /// One app's draw, which is often a small part of a watt.
    public static func draw(_ watts: Double) -> Quantity {
        watts < 1 ? Quantity(whole: watts * 1000, "mW") : Quantity(watts, "W")
    }

    /// Memory counts in 1024s, as Activity Monitor and the Mac's own spec do.
    public static func memory(_ bytes: Double) -> Quantity { scaled(bytes / 1_048_576, by: 1024, ["MB", "GB", "TB"]) }

    /// Storage counts in 1000s, as Finder does.
    public static func storage(_ bytes: Double) -> Quantity { scaled(bytes / 1e6, by: 1000, ["MB", "GB", "TB"]) }

    /// Never below a kilobyte: a few bytes a second is nothing happening.
    public static func rate(_ bytesPerSecond: Double) -> Quantity {
        let kilobytes = bytesPerSecond / 1000
        return kilobytes < 1 ? Quantity(whole: 0, "KB/s") : scaled(kilobytes, by: 1000, ["KB/s", "MB/s", "GB/s"])
    }

    /// "2h 19m", "2h", "45m".
    public static func duration(minutes: Int) -> String {
        switch (minutes / 60, minutes % 60) {
        case (0, let minutes): "\(minutes)m"
        case (let hours, 0): "\(hours)h"
        case (let hours, let minutes): "\(hours)h \(minutes)m"
        }
    }

    private static func scaled(_ number: Double, by base: Double, _ units: [String]) -> Quantity {
        var number = number, unit = 0
        // 999.6 MB rounds to 1000, which belongs to the next unit
        while number.rounded() >= base, unit < units.count - 1 {
            number /= base
            unit += 1
        }
        return Quantity(number, units[unit])
    }
}
