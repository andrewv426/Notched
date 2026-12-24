import NotchedCore

/// Reads the Mac at the pace the state asks for. A new pace reads at once, so opening the Status page
/// does not wait for the next turn.
@MainActor
final class SystemSampler {
    private let reader = SystemReader()
    private let deliver: @MainActor (SystemReading) -> Void
    private var pace: StatusPace?
    private nonisolated(unsafe) var reading: Task<Void, Never>?

    init(deliver: @escaping @MainActor (SystemReading) -> Void) {
        self.deliver = deliver
    }

    deinit { reading?.cancel() }

    func stop() {
        reading?.cancel()
        reading = nil
        pace = nil
    }

    func reflect(_ pace: StatusPace) {
        guard pace != self.pace else { return }
        self.pace = pace
        reading?.cancel()
        reading = Task { [reader, deliver] in
            while !Task.isCancelled {
                let now = await reader.read(detailed: pace == .live)
                guard !Task.isCancelled else { return }
                deliver(now)
                // room for macOS to line the wake-up up with others
                try? await Task.sleep(for: pace.interval, tolerance: pace.interval / 5)
            }
        }
    }
}
