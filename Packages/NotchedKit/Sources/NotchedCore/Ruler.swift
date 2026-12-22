/// How a run is drawn as a row of notches: about sixty at most, each a round number of seconds, with
/// a taller one on every round minute. The same length always gives the same ruler, so switching
/// between phases redraws only what differs.
public struct Ruler: Equatable, Sendable {
    /// What one notch stands for.
    public let step: Int
    /// How many steps the run spans. One more notch than this is drawn, to close the last step.
    public let steps: Int
    /// Every nth notch is taller.
    public let majorEvery: Int

    static let maxSteps = 60
    private static let scales: [(step: Int, majorEvery: Int)] = [
        (1, 10), (5, 12), (10, 6), (15, 4), (30, 10), (60, 5), (120, 5), (300, 6), (600, 6), (1200, 3),
    ]

    public init(_ total: TimerDuration) {
        let scale = Self.scales.first { $0.step * Self.maxSteps >= total.seconds } ?? Self.scales[Self.scales.count - 1]
        step = scale.step
        majorEvery = scale.majorEvery
        steps = (total.seconds + scale.step - 1) / scale.step
    }

    /// The notch the run has reached: 0 at the start, `steps` only once it is over.
    public func reached(by elapsed: Duration) -> Int {
        min(max(Int(elapsed.components.seconds) / step, 0), steps)
    }
}
