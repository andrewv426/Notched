import AppKit
import SwiftUI

/// A borderless, transparent, non-activating panel over the menu bar at the notch. Its frame is the
/// fixed canvas and changes only when screens change; the visible shape animates inside it in
/// SwiftUI. Click-through is `ignoresMouseEvents` alone, set by the controller.
final class NotchPanel: NSPanel {
    init<Content: View>(frame: CGRect, content: Content, willOpenMenu: @escaping () -> Void) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        // Above the menu bar (.mainMenu), so the shape draws over it next to the notch.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isRestorable = false
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        let host = ClickThroughHostingView(rootView: content)
        // SwiftUI must never resize the window: the canvas is fixed.
        host.sizingOptions = []
        host.willOpenMenu = willOpenMenu
        contentView = host
    }

    var allowsKeyInput = false

    /// Key only while composing an inline agent reply, so hovering and clicking never steal focus.
    override var canBecomeKey: Bool { allowsKeyInput }
    override var canBecomeMain: Bool { false }
}

/// Takes the first click even though the panel is not key, so buttons work on hover without
/// a click to focus the panel first.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    var willOpenMenu: () -> Void = {}

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// SwiftUI hands out the menu it built last. Laying out first builds it from what was just read.
    override func menu(for event: NSEvent) -> NSMenu? {
        willOpenMenu()
        layoutSubtreeIfNeeded()
        return super.menu(for: event)
    }
}
