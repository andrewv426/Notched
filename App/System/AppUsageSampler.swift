import NotchedCore

/// Reads processes only while the state asks, which is while a by-app view shows.
@MainActor
final class AppUsageSampler {
    private let reader = AppUsageReader()
    private let deliver: @MainActor (UsageReading) -> Void
    private var metric: StatusMetric?
    private var reading: Task<Void, Never>?

    init(deliver: @escaping @MainActor (UsageReading) -> Void) {
        self.deliver = deliver
    }

    func stop() { reflect(nil) }

    func reflect(_ metric: StatusMetric?) {
        guard metric != self.metric else { return }
        self.metric = metric
        reading?.cancel()
        guard let metric else { return }
        reading = Task { [reader, deliver] in
            // a second reading soon, so rates do not keep the view waiting. memory is no rate, and
            // its reading is the costly one
            var wait = Duration.seconds(metric == .memory ? 10 : 1)
            while !Task.isCancelled {
                let now = await reader.read(metric)
                guard !Task.isCancelled else { return }
                deliver(now)
                // app sizes do not move while anyone looks
                if metric == .storage { return }
                try? await Task.sleep(for: wait, tolerance: wait / 5)
                wait = .seconds(metric == .memory ? 10 : 2)
            }
        }
    }
}
