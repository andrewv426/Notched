/// What a run is for. A focus is followed by a break, and the break by a focus.
public enum Phase: Hashable, Sendable, CaseIterable {
    case focus
    case rest

    var next: Phase { self == .focus ? .rest : .focus }

    /// The lengths, in minutes, one click away in the open notch. Any other is dialled.
    public var presets: [Int] { self == .focus ? [25, 50, 90] : [5, 10, 15] }
}
