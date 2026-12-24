import IOKit

/// What the whole Mac draws, from the system management controller's `PSTR` key. Apple does not
/// document the controller; the message layout below is the one every Mac monitor has used for years.
/// Any answer that does not fit it reads as no sensor, and a virtual machine has none.
final class PowerSensor {
    private let connection: io_connect_t

    init?() {
        let controller = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard controller != 0 else { return nil }
        defer { IOObjectRelease(controller) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(controller, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        self.connection = connection
    }

    deinit { IOServiceClose(connection) }

    func watts() -> Double? {
        let key = Self.code("PSTR")
        var ask = Message()
        ask.key = key
        ask.command = 9 // describe the key
        guard let info = send(ask)?.info, info.type == Self.code("flt "), info.size == 4 else { return nil }
        ask.info.size = info.size
        ask.command = 5 // read it
        guard let answer = send(ask) else { return nil }
        let watts = Double(Float(bitPattern: answer.value.0))
        return (0..<1_000).contains(watts) ? watts : nil
    }

    private func send(_ message: Message) -> Message? {
        var message = message, answer = Message()
        var size = MemoryLayout<Message>.stride
        guard IOConnectCallStructMethod(connection, 2, &message, size, &answer, &size) == KERN_SUCCESS,
              answer.result == 0 else { return nil }
        return answer
    }

    private static func code(_ name: String) -> UInt32 { name.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    /// 80 bytes, the same for the question and the answer.
    private struct Message {
        var key: UInt32 = 0
        var version: (UInt32, UInt16) = (0, 0)
        var limits: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var info = Info()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var index: UInt32 = 0
        var value: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0, 0, 0)
    }

    private struct Info {
        var size: UInt32 = 0
        var type: UInt32 = 0
        var attributes: UInt8 = 0
        var padding: (UInt8, UInt8, UInt8) = (0, 0, 0)
    }
}
