import AppKit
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
                                    let isComposing = agents.composer?.session == session.id
                                    AgentRow(session: session, entry: entry, now: .now,
                                             dismissable: session.status != .working && !agents.isDismissed(session),
                                             isSending: agents.isSending(session),
                                             isComposing: isComposing,
                                             open: { send(.agentActivated(session.id)) },
                                             toggle: { send(.agentSubagentsToggled(session.id)) },
                                             dismiss: { send(.agentDismissed(session.id)) },
                                             allow: { send(.agentReplySend(session.id, .allow)) },
                                             deny: { send(.agentReplySend(session.id, .deny(nil))) },
                                             beginReply: { send(.agentReplyBegin(session.id)) })
                                        .frame(height: AgentListMetrics.row)
                                        .transition(.blurReplace)
                                    if let composer = agents.composer, composer.session == session.id {
                                        ReplyComposerView(session: session, composer: composer, send: send)
                                            .padding(.top, 4)
                                            .padding(.bottom, 2)
                                            .transition(.blurReplace)
                                    }
                                    ForEach(entry.shown) { child in
                                        SubagentRow(session: child, now: .now,
                                                    dismissable: child.status.needsInput && !agents.isDismissed(child),
                                                    open: { send(.agentActivated(child.id)) },
                                                    dismiss: { send(.agentDismissed(child.id)) })
                                            .frame(height: AgentListMetrics.subagent)
                                            .transition(.blurReplace)
                                        if let composer = agents.composer, composer.session == child.id {
                                            ReplyComposerView(session: child, composer: composer, send: send)
                                                .padding(.top, 4)
                                                .padding(.bottom, 2)
                                                .transition(.blurReplace)
                                        }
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
                    .animation(Motion.swap, value: agents.composer?.session)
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
    let isSending: Bool
    let isComposing: Bool
    let open: () -> Void
    let toggle: () -> Void
    let dismiss: () -> Void
    let allow: () -> Void
    let deny: () -> Void
    let beginReply: () -> Void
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

    @ViewBuilder
    private var trailing: some View {
        if session.status == .permission, session.canReply {
            HStack(spacing: 4) {
                if isSending {
                    WorkingDial(size: 13)
                        .padding(.horizontal, 8)
                } else {
                    Button(action: deny) {
                        Text("Deny")
                            .font(.label(11, .medium))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 9)
                            .frame(height: 23)
                            .background(Palette.fillHover, in: Capsule())
                    }
                    .buttonStyle(Touch(hoverScale: 1.04))
                    .help("Deny this tool request")

                    Button(action: allow) {
                        Text("Allow")
                            .font(.label(11, .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .frame(height: 23)
                            .background(Palette.ink, in: Capsule())
                    }
                    .buttonStyle(Touch(hoverScale: 1.04))
                    .help("Allow this tool request")

                    compactIcon(.reply, active: isComposing, help: "Deny with a reason", action: beginReply)
                    if session.host != nil {
                        compactIcon(.external, active: false, help: "Open in \(session.id.tool.name)", action: open)
                    }
                }
            }
            .padding(.leading, 6)
        } else if session.status == .question, session.canReply {
            HStack(spacing: 4) {
                if isSending {
                    WorkingDial(size: 13)
                        .padding(.horizontal, 8)
                } else {
                    Button(action: beginReply) {
                        Text("Reply")
                            .font(.label(11, .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .frame(height: 23)
                            .background(Palette.ink, in: Capsule())
                    }
                    .buttonStyle(Touch(hoverScale: 1.04))
                    .help("Reply inline in Notched")

                    if session.host != nil {
                        compactIcon(.external, active: false, help: "Open in \(session.id.tool.name)", action: open)
                    }
                }
            }
            .padding(.leading, 6)
        } else {
            // Opens the app like the rest of the row. Apart from it so the subagent count can sit between.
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

    private func compactIcon(_ glyph: Glyph, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            GlyphIcon(glyph, size: 11, pen: 1.7)
                .foregroundStyle(active ? Palette.ink : Palette.secondary)
                .frame(width: 23, height: 23)
                .background(Circle().fill(active ? Palette.fillHover : Palette.fill))
                .contentShape(Circle())
        }
        .buttonStyle(Touch(hoverScale: 1.08))
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct ReplyComposerView: View {
    let session: AgentSession
    let composer: AgentReplyComposer
    let send: (NotchEvent) -> Void

    private var trimmed: String { composer.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !composer.isSending && !trimmed.isEmpty }
    private var placeholder: String {
        session.status == .permission ? "Reason for denying…" : "Reply to \(session.id.tool.name)…"
    }

    private func submit() {
        guard canSend else { return }
        let decision: AgentReplyDecision = session.status == .permission ? .deny(trimmed) : .answer(trimmed)
        send(.agentReplySend(session.id, decision))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if session.toolName == "ExitPlanMode" {
                Button {
                    send(.agentReplySend(session.id, .allow))
                } label: {
                    HStack(spacing: 4) {
                        GlyphIcon(.check, size: 10, pen: 2)
                        Text("Approve plan")
                            .font(.label(11, .medium))
                    }
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(Palette.fillHover, in: Capsule())
                }
                .buttonStyle(Touch(hoverScale: 1.04))
                .disabled(composer.isSending)
            }

            ZStack(alignment: .topLeading) {
                if composer.text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary)
                        .padding(.top, 2)
                        .padding(.leading, 4)
                        .allowsHitTesting(false)
                }
                ComposerTextView(
                    text: Binding(
                        get: { composer.text },
                        set: { send(.agentReplyTextChanged($0)) }
                    ),
                    isEditable: !composer.isSending,
                    onSubmit: submit,
                    onCancel: { send(.agentReplyCancel) }
                )
                .frame(height: 36)
            }

            HStack(spacing: 6) {
                if let error = composer.error {
                    Text(error)
                        .font(.label(10))
                        .foregroundStyle(Palette.accent)
                        .lineLimit(1)
                    if session.host != nil {
                        Button("Open") { send(.agentActivated(session.id)) }
                            .buttonStyle(Touch(hoverScale: 1.04))
                            .font(.label(10, .semibold))
                            .foregroundStyle(Palette.ink)
                    }
                } else {
                    Text("Esc to cancel")
                        .font(.label(10))
                        .foregroundStyle(Palette.tertiary)
                }
                Spacer()
                Button(action: submit) {
                    Group {
                        if composer.isSending {
                            WorkingDial(size: 12)
                        } else {
                            GlyphIcon(.arrowUp, size: 12, pen: 2)
                                .foregroundStyle(canSend ? .black : Palette.tertiary)
                        }
                    }
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(canSend || composer.isSending ? Palette.ink : Palette.fillHover))
                    .contentShape(Circle())
                }
                .buttonStyle(Touch(hoverScale: 1.08))
                .disabled(!canSend)
                .help("Send reply")
                .accessibilityLabel("Send reply")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Palette.fill)
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Palette.hairline, lineWidth: 1))
        )
    }
}

private struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder

        let textView = ReplyNSTextView()
        textView.delegate = context.coordinator
        textView.onSubmit = { context.coordinator.parent.onSubmit() }
        textView.onCancel = { context.coordinator.parent.onCancel() }
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = .systemFont(ofSize: 12)
        textView.textColor = NSColor(white: 0.97, alpha: 1)
        textView.insertionPointColor = NSColor(white: 0.97, alpha: 1)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text
        textView.isEditable = isEditable

        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? ReplyNSTextView else { return }
        if textView.string != text {
            textView.string = text
        }
        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView

        init(parent: ComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }
}

private final class ReplyNSTextView: NSTextView {
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}
    private var focusedOnce = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !focusedOnce else { return }
        focusedOnce = true
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        // Esc cancels the composer
        if event.keyCode == 53 {
            onCancel()
            return
        }
        // Enter submits; Shift+Enter inserts a newline
        if (event.keyCode == 36 || event.keyCode == 76), !event.modifierFlags.contains(.shift) {
            onSubmit()
            return
        }
        super.keyDown(with: event)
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
