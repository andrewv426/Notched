import CoreGraphics

/// What the notch is drawn as. Derived from state (`NotchState.layout`), never stored.
/// `CaseIterable` so the panel's canvas is computed from every case instead of a hand-kept maximum.
public enum NotchLayout: Hashable, Sendable, CaseIterable {
    /// Idle and closed: exactly the hardware notch (or the fallback pill).
    case dormant
    /// agents only, with a project and agent name or count
    case peek
    /// Running or paused and closed: wings either side of the notch, a ring on the left and the
    /// remaining time on the right.
    case glance
    /// Music playing and closed: the same wings as the timer's, artwork on the left and a waveform
    /// on the right.
    case music
    /// Finished, not yet seen, and closed: the same wings, pulsing "Done".
    case alert
    /// an agent finished or needs input
    case callout
    /// two or more activities share the strip
    case combined
    /// Open: the full panel hanging below the notch.
    case expanded

    public var showsActivityStrip: Bool { self == .peek || self == .callout || self == .combined }
}

/// Where the notch is and how big each layout is, in global AppKit coordinates (origin bottom-left).
/// Built once per screen configuration and replaced whole when screens change. It owns the only
/// conversion from a layout to a screen rect, so drawing and hit-testing cannot disagree.
public struct NotchGeometry: Equatable, Sendable {
    /// The screen the notch is on.
    public let screenFrame: CGRect
    /// The camera cutout, or a pill flush with the top centre when the screen has none.
    public let notch: CGRect
    public let hasHardwareNotch: Bool

    /// `hardwareNotch == nil` (an external display, a closed lid, a VM) → a pill of
    /// `Metrics.fallbackNotch` size at the top centre of `screenFrame`.
    public init(screenFrame: CGRect, hardwareNotch: CGRect?) {
        self.screenFrame = screenFrame
        if let hardwareNotch {
            notch = hardwareNotch
            hasHardwareNotch = true
        } else {
            let size = Metrics.fallbackNotch
            notch = CGRect(x: screenFrame.midX - size.width / 2, y: screenFrame.maxY - size.height,
                           width: size.width, height: size.height)
            hasHardwareNotch = false
        }
    }

    /// From what `NSScreen` reports: the top safe-area inset is the notch's height, and the gap
    /// between the two auxiliary top areas (the menu bar either side) is its width. Without an inset
    /// or either area, the screen has no notch.
    public init(screenFrame: CGRect, topInset: CGFloat, auxiliaryTopLeft: CGRect?, auxiliaryTopRight: CGRect?) {
        var cutout: CGRect?
        if topInset > 0, let left = auxiliaryTopLeft, let right = auxiliaryTopRight, right.minX > left.maxX {
            cutout = CGRect(x: left.maxX, y: screenFrame.maxY - topInset, width: right.minX - left.maxX, height: topInset)
        }
        self.init(screenFrame: screenFrame, hardwareNotch: cutout)
    }

    /// size of the black shape for a layout
    public func size(for layout: NotchLayout) -> CGSize { activeRect(for: layout).size }

    /// The panel's fixed frame: the union of every layout's rect. The window never resizes when the
    /// notch opens or closes; SwiftUI animates the shape inside it, and `ignoresMouseEvents` keeps
    /// the rest of the canvas click-through.
    public var canvas: CGRect {
        NotchLayout.allCases.map(activeRect(for:)).reduce(agentsPanel) { $0.union($1) }
    }

    public var agentsPanel: CGRect {
        let panel = activeRect(for: .expanded)
        let height = notch.height + Metrics.agentsBody
        return CGRect(x: panel.minX, y: screenFrame.maxY - height, width: panel.width, height: height)
    }

    /// The shape's rect for a layout. One rect decides both "is the pointer on the notch" and
    /// "does the window take this click".
    public func activeRect(for layout: NotchLayout) -> CGRect {
        let s: CGSize
        switch layout {
        case .dormant: return notch
        case .glance, .music, .alert: s = CGSize(width: notch.width + 2 * Metrics.wing, height: notch.height)
        case .peek, .callout: return activityRect(for: [.agents])
        case .combined:
            return activityRect(for: [.timer, .agents]).union(activityRect(for: [.timer, .music]))
                .union(activityRect(for: [.agents, .music]))
        case .expanded:
            s = CGSize(width: max(notch.width + 2 * Metrics.panelWing, Metrics.panelMinWidth),
                       height: notch.height + Metrics.panelBody)
        }
        return CGRect(x: notch.midX - s.width / 2, y: screenFrame.maxY - s.height, width: s.width, height: s.height)
    }

    public func activityRect(for pages: [PanelPage]) -> CGRect {
        activitySections(for: pages).reduce(notch) { $0.union($1.rect) }
    }

    /// split the agent badges around the camera when agents are alone
    public func activitySections(for pages: [PanelPage]) -> [(page: PanelPage, rect: CGRect)] {
        let compact = pages == [.timer, .agents]
        let splitAgents = pages == [.agents]
        let pages = pages.flatMap { splitAgents && $0 == .agents ? [.agents, .agents] : [$0] }
        let widths = pages.map { page -> CGFloat in
            if compact { return Metrics.timerAgentWidth }
            return page == .agents ? (splitAgents ? Metrics.agentBadgeWidth : Metrics.agentWidth) : Metrics.activitySideWidth
        }
        let width = widths.reduce(0, +)
        var x = hasHardwareNotch ? notch.minX - (widths.first ?? 0) : notch.midX - width / 2
        return pages.enumerated().map { index, page in
            if index == 1, hasHardwareNotch { x = notch.maxX }
            let width = widths[index]
            let rect = CGRect(x: x, y: notch.minY, width: width, height: notch.height)
            x += width
            return (page, rect)
        }
    }

    enum Metrics {
        static let fallbackNotch = CGSize(width: 180, height: 26)
        /// Fits a ring on the left and "1:02:03" on the right.
        static let wing: CGFloat = 56
        static let activitySideWidth: CGFloat = 86
        static let agentWidth: CGFloat = 106
        static let agentBadgeWidth: CGFloat = 54
        static let timerAgentWidth: CGFloat = 72
        static let panelWing: CGFloat = 90
        static let panelMinWidth: CGFloat = 432
        static let panelBody: CGFloat = 104
        static let agentsBody: CGFloat = 204
    }
}
