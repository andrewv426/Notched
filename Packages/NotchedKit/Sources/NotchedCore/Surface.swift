/// Whether the notch is open. A click opens it; once open, the pointer leaving closes it after a
/// grace period. The timing is a timestamp in state: `deadline` is the next instant it changes on
/// its own, and the shell keeps one wake-up armed for it. There are no timers in the domain.
public struct Surface: Equatable, Sendable {
    /// The pointer's side of the notch shape, and since when. It changes only on a crossing, so a
    /// stream of 120 Hz mouse moves leaves this value, and SwiftUI, untouched.
    public enum Pointer: Equatable, Sendable {
        case inside(since: Instant)
        case outside(since: Instant)
    }

    public internal(set) var isOpen = false
    public internal(set) var pointer: Pointer
    /// Open until something closes it by name: neither the pointer nor a click elsewhere does.
    private var isHeld = false
    /// Open while typing a reply: pointer leaving does not close it, but clicking outside still does.
    private var isComposing = false

    /// Leaving the open notch closes it after this long, so a slight overshoot does not.
    public static let grace: Duration = .milliseconds(450)

    init(now: Instant) {
        pointer = .outside(since: now)
    }

    public var isPointerInside: Bool {
        if case .inside = pointer { return true }
        return false
    }

    /// While open with the pointer outside since `s`, the notch closes at `s + grace`.
    var deadline: Instant? {
        if isOpen, !isHeld, !isComposing, case .outside(let s) = pointer { return s.advanced(by: Self.grace) }
        return nil
    }

    /// Records a crossing. The same side as before changes nothing (and keeps `since`).
    mutating func pointerMoved(inside: Bool, at now: Instant) {
        guard inside != isPointerInside else { return }
        pointer = inside ? .inside(since: now) : .outside(since: now)
    }

    /// A click on the closed notch opens it. A click outside the open notch closes it.
    mutating func pointerDown(inside: Bool) {
        isOpen = inside || isHeld
    }

    mutating func setComposing(_ composing: Bool, at now: Instant) {
        if isComposing, !composing, case .outside = pointer {
            pointer = .outside(since: now)
        }
        isComposing = composing
    }

    mutating func hold() {
        isOpen = true
        isHeld = true
    }

    mutating func close() {
        isOpen = false
        isHeld = false
        isComposing = false
    }

    /// Closes the notch once the grace period has passed. Idempotent.
    mutating func settle(at now: Instant) {
        if let deadline, now >= deadline { isOpen = false }
    }
}
