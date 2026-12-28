/// Whether Notched opens at login. Only macOS keeps this, and it is asked again whenever the menu opens.
public enum LoginItem: Equatable, Sendable {
    case off
    case on
    /// Registered, but switched off in System Settings, and only the user can switch it on there.
    case needsApproval
    /// This copy of the app will not be there at the next login, so it is never registered.
    case unavailable

    /// macOS opens the app from the path it had when it was registered. A disk image is not mounted at
    /// login, and neither is the read-only place macOS runs a downloaded app from until it is moved.
    public static func canOpenAtLogin(path: String, volumeIsReadOnly: Bool) -> Bool {
        !volumeIsReadOnly && !path.contains("/AppTranslocation/")
    }

    /// What to tell the user after they asked to turn it on or off, with `self` as macOS now has it.
    /// Nil when it is as they wanted.
    public func problem(turningOn: Bool, error: String?) -> SetupDialog? {
        if self == (turningOn ? .on : .off) { return nil }
        if turningOn, self == .needsApproval {
            return SetupDialog("macOS Needs Your Approval", [
                "Notched is switched off under Login Items in System Settings. Switch it on there and it opens at login.",
            ], buttons: [.openSettings, .cancel])
        }
        return SetupDialog("Could Not Change Open at Login", [
            error.map { "macOS said:\n" + $0 } ?? "macOS gave no reason.",
        ])
    }
}
