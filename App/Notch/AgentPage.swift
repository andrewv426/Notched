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
                                ForEach(group.sessions) { session in
                                    AgentRow(session: session, now: .now,
                                             dismissable: session.status != .working && !agents.isDismissed(session),
                                             open: { send(.agentActivated(session.id)) },
                                             dismiss: { send(.agentDismissed(session.id)) })
                                        .frame(height: AgentListMetrics.row)
                                        .transition(.blurReplace)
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

private struct AgentRow: View {
    let session: AgentSession
    let now: Instant
    let dismissable: Bool
    let open: () -> Void
    let dismiss: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 2) {
            row
            if dismissable {
                Button(action: dismiss) {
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
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1))
        .help("Bring \(session.id.tool.name)'s app to the front")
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
                badge
                    .frame(width: 13, height: 13)
                    .background(Circle().fill(.black).padding(-2))
                    .offset(x: 5, y: 5)
            }
    }

    @ViewBuilder
    private var badge: some View {
        if session.status == .working {
            WorkingDial(size: 12)
        } else {
            Circle()
                .fill(session.status.wantsUser ? Palette.accent : Palette.ink)
                .overlay(GlyphIcon(session.status.glyph, size: 8.5, pen: 2.4).foregroundStyle(.black))
        }
    }
}
