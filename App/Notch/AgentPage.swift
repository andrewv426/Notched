import NotchedCore
import SwiftUI

extension AgentStatus {
    /// Whether the status asks something of the user. These are the only ones in the accent.
    var wantsUser: Bool { needsInput || self == .failed }

    var glyph: Glyph {
        switch self {
        case .working: .agents
        case .permission: .key
        case .question: .question
        case .done: .check
        case .failed: .alert
        }
    }
}

extension AgentSession {
    /// what the agent is doing or waiting for
    var detail: String {
        switch status {
        case .working: toolDetail ?? toolName.map { "Using \($0)" } ?? promptPreview ?? "Working"
        case .permission: toolDetail ?? toolName.map { "Allow \($0)?" } ?? "Needs permission"
        case .question: toolName == "ExitPlanMode" ? "Plan to review" : "Has a question"
        case .done: promptPreview ?? "Completed"
        case .failed: "Failed"
        }
    }

    func elapsed(at now: Instant) -> String {
        let minutes = Int(since.duration(to: now).components.seconds / 60)
        if minutes < 1 { return "now" }
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
    }
}

private extension AgentGroup.Kind {
    var title: String {
        switch self {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .completed: "Completed"
        }
    }
}

struct AgentPage: View {
    let agents: AgentBoard
    let send: (NotchEvent) -> Void

    var body: some View {
        let groups = agents.groups
        if groups.isEmpty {
            Text("No agents running")
                .font(.label(12))
                .foregroundStyle(Palette.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: AgentListMetrics.groupGap) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 0) {
                                header(group.kind).frame(height: AgentListMetrics.header)
                                ForEach(group.entries) { entry in
                                    let session = entry.session
                                    AgentRow(session: session, entry: entry, now: .now,
                                             dismissable: session.status != .working && !agents.isDismissed(session),
                                             open: { send(.agentActivated(session.id)) },
                                             toggle: { send(.agentSubagentsToggled(session.id)) },
                                             dismiss: { send(.agentDismissed(session.id)) })
                                        .frame(height: AgentListMetrics.row)
                                        .transition(.blurReplace)
                                    ForEach(entry.shown) { child in
                                        SubagentRow(session: child, now: .now,
                                                    dismissable: child.status.needsInput && !agents.isDismissed(child),
                                                    open: { send(.agentActivated(child.id)) },
                                                    dismiss: { send(.agentDismissed(child.id)) })
                                            .frame(height: AgentListMetrics.subagent)
                                            .transition(.blurReplace)
                                    }
                                }
                            }
                            .transition(.blurReplace)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, AgentListMetrics.top)
                    .padding(.bottom, AgentListMetrics.bottom)
                    .animation(Motion.swap, value: groups)
                }
                .scrollIndicators(.never)
            }
        }
    }

    private func header(_ kind: AgentGroup.Kind) -> some View {
        HStack {
            Text(kind.title)
                .font(.label(11))
                .foregroundStyle(Palette.tertiary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if kind == .completed {
                Button("Clear") { send(.agentsFinishedCleared) }
                    .buttonStyle(Touch(hoverScale: 1.03))
                    .font(.label(11))
                    .foregroundStyle(Palette.secondary)
                    .help("Clear every completed turn")
            }
        }
        .padding(.horizontal, 8)
    }
}

private struct DismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            GlyphIcon(.close, size: 11, pen: 1.8)
                .foregroundStyle(Palette.tertiary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1.15))
        .help("Clear this notification")
        .accessibilityLabel("Clear this notification")
    }
}

/// Folds and unfolds a session's subagents. Its own button, so the row still opens the agent's app.
private struct Disclosure: View {
    let entry: AgentEntry
    let action: () -> Void

    var body: some View {
        let total = entry.subagents.count
        let title = entry.working > 0 ? "\(entry.working) of \(total) working" : "\(total) subagent\(total == 1 ? "" : "s")"
        Button(action: action) {
            HStack(spacing: 4) {
                GlyphIcon(.branch, size: 12)
                Text("\(total)").font(.label(11).monospacedDigit())
                GlyphIcon(.chevron, size: 10, pen: 2)
                    .rotationEffect(.degrees(entry.isExpanded ? 180 : 0))
            }
            .foregroundStyle(entry.asks ? Palette.accent : Palette.secondary)
            .padding(.horizontal, 4)
            .fixedSize()
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1.08))
        .help(entry.isExpanded ? "Hide subagents" : "Show subagents")
        .accessibilityLabel("Subagents, \(title), \(entry.isExpanded ? "expanded" : "collapsed")")
    }
}

private struct SubagentRow: View {
    let session: AgentSession
    let now: Instant
    let dismissable: Bool
    let open: () -> Void
    let dismiss: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 2) {
            Button(action: open) {
                HStack(spacing: 8) {
                    StatusBadge(status: session.status)
                        .frame(width: 13, height: 13)
                    // a finished one has only its title to say: the badge has the rest
                    let isOver = session.status.isFinished
                    Text(session.name ?? "Subagent")
                        .font(.label(12, .medium))
                        .foregroundStyle(isOver ? Palette.secondary : Palette.ink)
                        .frame(maxWidth: isOver ? .infinity : 130, alignment: .leading)
                        .fixedSize(horizontal: !isOver, vertical: false)
                    if !isOver {
                        Text(session.detail)
                            .font(.system(size: 11, design: session.status == .permission && session.toolDetail != nil ? .monospaced : .default))
                            .foregroundStyle(session.status.wantsUser ? Palette.accent : Palette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text(session.elapsed(at: now))
                        .font(.label(11).monospacedDigit())
                        .foregroundStyle(Palette.tertiary)
                        .fixedSize()
                }
                .lineLimit(1)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(Touch(hoverScale: 1))
            .help("Bring \(session.id.tool.name)'s app to the front")
            .accessibilityLabel("\(session.name ?? "Subagent"), \(session.status.rawValue), \(session.detail)")
            if dismissable { DismissButton(action: dismiss) }
        }
        // the name starts where the session's does
        .padding(.leading, 26)
        .padding(.trailing, dismissable ? 2 : 8)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.fill.opacity(hovering ? 1 : 0)))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct AgentRow: View {
    let session: AgentSession
    let entry: AgentEntry
    let now: Instant
    let dismissable: Bool
    let open: () -> Void
    let toggle: () -> Void
    let dismiss: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 2) {
            row
            if !entry.subagents.isEmpty { Disclosure(entry: entry, action: toggle).padding(.leading, 4) }
            trailing
            if dismissable { DismissButton(action: dismiss) }
        }
        .padding(.leading, 8)
        .padding(.trailing, dismissable ? 2 : 8)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.fill.opacity(hovering ? 1 : 0)))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var row: some View {
        Button(action: open) {
            HStack(spacing: 11) {
                AgentTile(session: session)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(session.project)
                            .font(.label(13, .semibold))
                            .layoutPriority(1)
                        if let branch = session.branch {
                            HStack(spacing: 3) {
                                GlyphIcon(.branch, size: 10)
                                Text(branch).font(.label(11))
                            }
                            .foregroundStyle(Palette.tertiary)
                        }
                    }
                    Text(session.detail)
                        .font(.system(size: 11, design: session.status == .permission && session.toolDetail != nil ? .monospaced : .default))
                        .foregroundStyle(session.status == .failed ? Palette.accent : Palette.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1))
        .help("Bring \(session.id.tool.name)'s app to the front")
        .accessibilityValue(session.elapsed(at: now))
    }

    /// Opens the app like the rest of the row. Apart from it so the subagent count can sit between.
    private var trailing: some View {
        Button(action: open) {
            Group {
                if session.status.needsInput, session.host != nil {
                    Text("Open")
                        .font(.label(11, .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .frame(height: 23)
                        .background(Palette.ink, in: Capsule())
                } else {
                    Text(session.elapsed(at: now))
                        .font(.label(11).monospacedDigit())
                        .foregroundStyle(Palette.tertiary)
                        .fixedSize()
                }
            }
            .padding(.leading, 9)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1))
        .accessibilityHidden(true)
    }
}

/// Whose session it is, and how it stands: the agent's mark, with the status on its corner.
private struct AgentTile: View {
    let session: AgentSession

    var body: some View {
        AgentMark(tool: session.id.tool, size: 15)
            .frame(width: 28, height: 28)
            .background(Palette.fillHover, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                StatusBadge(status: session.status)
                    .frame(width: 13, height: 13)
                    .background(Circle().fill(.black).padding(-2))
                    .offset(x: 5, y: 5)
            }
    }
}

private struct StatusBadge: View {
    let status: AgentStatus

    var body: some View {
        if status == .working {
            WorkingDial(size: 12)
        } else {
            Circle()
                .fill(status.wantsUser ? Palette.accent : Palette.ink)
                .overlay(GlyphIcon(status.glyph, size: 8.5, pen: 2.4).foregroundStyle(.black))
        }
    }
}
