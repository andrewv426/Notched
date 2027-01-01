/// A standard dialog of the right-click menu, as text, so what it says is tested without a window.
public struct SetupDialog: Equatable, Sendable {
    /// The raw value is the button's title.
    public enum Button: String, Sendable {
        case allow = "Allow"
        case addHooks = "Add Hooks"
        case removeHooks = "Remove Hooks"
        case openSettings = "Open System Settings"
        case cancel = "Cancel"
        case ok = "OK"
    }

    public static let t3Access = SetupDialog("Show T3 Code threads?", [
        "While T3 Code is running, Notched can read thread titles, project paths and agent activity from its local database. These can appear in the notch even without hooks.",
        "This is read-only. Turn off Show T3 Code Threads in the notch menu to stop reading and clear these details.",
    ], buttons: [.allow, .cancel])

    public let title: String
    public let text: String
    /// The first one answers Return.
    public let buttons: [Button]

    init(_ title: String, _ paragraphs: [String?], buttons: [Button] = [.ok]) {
        self.title = title
        text = paragraphs.compactMap(\.self).joined(separator: "\n\n")
        self.buttons = buttons
    }
}
