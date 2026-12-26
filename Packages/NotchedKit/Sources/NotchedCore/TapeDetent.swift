import Foundation

/// The light detent at every fifth minute of the duration tape. The tape lags the finger as it nears
/// one and runs ahead between two, so a five is easier to stop on and every minute can still be had.
public enum TapeDetent {
    /// Minutes between detents.
    static let spacing = 5.0
    /// How much slower the tape moves on a detent, and faster halfway between two. 0 is none; 1 would stop it.
    static let strength = 0.4
    /// How far from the notch, in minutes, a five starts to grow.
    static let reach = 2.5

    private static let amplitude = strength * spacing / (2 * .pi)

    /// Where the tape is, in minutes, once the finger has travelled to `travel`.
    public static func position(travel: Double) -> Double {
        travel - amplitude * sin(2 * .pi * travel / spacing)
    }

    /// The inverse of `position`: where the finger is for a tape at `position`.
    public static func travel(position target: Double) -> Double {
        // it only ever climbs, and never strays further than the amplitude, so halve towards it
        var low = target - amplitude, high = target + amplitude
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if position(travel: middle) < target { low = middle } else { high = middle }
        }
        return (low + high) / 2
    }

    /// How large a five is drawn this many minutes from the notch: 1 under it, easing to 0.
    public static func emphasis(distance: Double) -> Double {
        let near = max(0, 1 - abs(distance) / reach)
        return near * near * (3 - 2 * near)
    }
}
