import CoreGraphics

/// The tour that a first launch opens with, and `Show Welcome` brings back: what Notched does, then
/// connecting the coding agents found on this Mac. It holds the notch open, and ends when that closes.
public struct Welcome: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        /// This copy will not be there at the next login, so it asks to be moved to Applications.
        case move
        case hello, focus, music
        /// Offers to add the hooks. The panel unfolds to name the files.
        case agents(showingFiles: Bool)
        case connecting
        case connected(HookRun)
        case ready
    }

    /// The agents found and their files, as they were when the tour began.
    public let setup: HookSetup
    public private(set) var step: Step

    init(setup: HookSetup, staysHere: Bool) {
        self.setup = setup
        step = staysHere ? .hello : .move
    }

    /// The agents the shell should add the hooks for now.
    public var request: HookSetup? { step == .connecting ? setup : nil }

    /// Carries out a button, or the script's answer. False when the tour is over.
    mutating func perform(_ action: WelcomeAction) -> Bool {
        switch (action, step) {
        case (.skip, .move): step = .hello
        case (.next, .hello): step = .focus
        case (.next, .focus): step = .music
        case (.next, .music): step = setup.files.isEmpty ? .ready : .agents(showingFiles: false)
        case (.next, .agents): step = .connecting
        case (.next, .connected), (.skip, .hello), (.skip, .agents): step = .ready
        case (.next, .ready): return false
        case (.toggleFiles, .agents(let shows)): step = .agents(showingFiles: !shows)
        // after a failure the button is there to try again
        case (.hooksAdded(let run), .connecting): step = run.succeeded ? .connected(run) : .agents(showingFiles: false)
        default: break
        }
        return true
    }

    /// The panel's height below the notch, when it needs more than the usual one.
    var body: CGFloat {
        guard case .agents(let showsFiles) = step else { return 0 }
        let body = NotchGeometry.Metrics.panelBody + WelcomeMetrics.fileRow
        guard showsFiles else { return body }
        let rows = CGFloat((setup.paths.count + 1) / 2 + 1)
        return min(body + rows * WelcomeMetrics.fileRow + 4, AgentListMetrics.maxBody)
    }
}

public enum WelcomeAction: Equatable, Sendable {
    /// Opens the notch on the tour's first step. `staysHere` is false for a copy run from a disk image.
    case begin(HookSetup, staysHere: Bool)
    /// The white button.
    case next
    /// The quiet button beside the camera, on the steps that have one.
    case skip
    case toggleFiles
    /// How adding the hooks went.
    case hooksAdded(HookRun)
}

public enum WelcomeMetrics {
    /// One line of the files the hooks change, two files to a line.
    public static let fileRow: CGFloat = 17
}
