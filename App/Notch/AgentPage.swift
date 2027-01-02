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
                                    let composer = agents.composer?.session == session.id ? agents.composer : nil
                                    AgentRow(session: session, entry: entry, now: .now,
                                             dismissable: session.status != .working && !agents.isDismissed(session),
                                             isSending: agents.isSending(session), composer: composer, send: send)
                                        .frame(height: AgentListMetrics.row)
                                        .transition(.blurReplace)
                                    if let composer, let prompt = session.prompt {
                                        ReplyField(session: session, prompt: prompt, composer: composer, send: send)
                                            .frame(height: AgentListMetrics.composer)
                                            .transition(.blurReplace)
                                    }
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

/// A row has at most one pill, and it answers the agent from here. Anything else is plain text.
private struct PillButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.label(11, .semibold))
                .foregroundStyle(isEnabled ? .black : Palette.tertiary)
                .padding(.horizontal, 11)
                .frame(height: 23)
                .background(isEnabled ? Palette.ink : Palette.fillHover, in: Capsule())
                .fixedSize()
        }
        .buttonStyle(Touch(hoverScale: 1.04))
    }
}

private struct TextButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.label(11))
                .foregroundStyle(Palette.secondary)
                .padding(.horizontal, 10)
                .fixedSize()
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1.04))
    }
}

private struct AgentRow: View {
    let session: AgentSession
    let entry: AgentEntry
    let now: Instant
    let dismissable: Bool
    let isSending: Bool
    let composer: AgentReplyComposer?
    let send: (NotchEvent) -> Void
    @State private var hovering = false

    /// A prompt that can be answered here goes away when it is answered, or when its app takes it back.
    private var showsDismiss: Bool { dismissable && session.prompt == nil }

    private func open() { send(.agentActivated(session.id)) }

    var body: some View {
        HStack(spacing: 2) {
            row
            if !entry.subagents.isEmpty {
                Disclosure(entry: entry) { send(.agentSubagentsToggled(session.id)) }.padding(.leading, 4)
            }
            trailing
            if showsDismiss { DismissButton { send(.agentDismissed(session.id)) } }
        }
        .padding(.leading, 8)
        .padding(.trailing, showsDismiss ? 2 : 8)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.fill.opacity(hovering ? 1 : 0)))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var row: some View {
        let isCommand = session.status == .permission && session.toolDetail != nil && composer?.error == nil
        return Button(action: open) {
            HStack(spacing: AgentTile.gap) {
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
                    Text(composer?.error ?? session.detail)
                        .font(.system(size: 11, design: isCommand ? .monospaced : .default))
                        // both ends of a command matter to whoever allows it
                        .truncationMode(isCommand ? .middle : .tail)
                        .foregroundStyle(session.status == .failed || composer?.error != nil ? Palette.accent : Palette.secondary)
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
        if isSending {
            WorkingDial(size: 13).padding(.horizontal, 8)
        } else if composer != nil {
            TextButton(title: "Cancel") { send(.agentReplyCancel) }
                // ends where the field below it does
                .padding(.trailing, -10)
        } else if let prompt = session.prompt {
            HStack(spacing: 0) {
                switch prompt {
                case .permission:
                    TextButton(title: "Deny") { send(.agentReplyBegin(session.id)) }
                    PillButton(title: "Allow") { send(.agentReplySend(session.id, .allow)) }
                case .plan:
                    TextButton(title: "Revise") { send(.agentReplyBegin(session.id)) }
                    PillButton(title: "Approve") { send(.agentReplySend(session.id, .allow)) }
                case .question:
                    PillButton(title: "Reply") { send(.agentReplyBegin(session.id)) }
                }
            }
            .padding(.leading, 6)
        } else {
            // Opens the app like the rest of the row. Apart from it so the subagent count can sit between.
            Button(action: open) {
                let opens = session.status.needsInput && session.host != nil
                Text(opens ? "Open" : session.elapsed(at: now))
                    .font(.label(11).monospacedDigit())
                    .foregroundStyle(opens ? Palette.secondary : Palette.tertiary)
                    .fixedSize()
                    .padding(.leading, 9)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(Touch(hoverScale: 1))
            .accessibilityHidden(true)
        }
    }
}

/// Where the user types an answer, under the row it belongs to and in line with its text.
private struct ReplyField: View {
    let session: AgentSession
    let prompt: AgentPrompt
    let composer: AgentReplyComposer
    let send: (NotchEvent) -> Void

    private var placeholder: String {
        switch prompt {
        case .permission: "What to do instead (optional)"
        case .plan: "What to change"
        case .question: "Reply to \(session.id.tool.name)"
        }
    }

    private func submit() {
        guard !composer.isSending, let decision = prompt.decision(typed: composer.text) else { return }
        send(.agentReplySend(session.id, decision))
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ComposerTextView(
                text: Binding(get: { composer.text }, set: { send(.agentReplyTextChanged($0)) }),
                isEditable: !composer.isSending,
                onSubmit: submit,
                onCancel: { send(.agentReplyCancel) }
            )
            .overlay(alignment: .topLeading) {
                if composer.text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.tertiary)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 30)
            .frame(maxHeight: .infinity)
            PillButton(title: prompt == .permission ? "Deny" : "Send", action: submit)
                .disabled(composer.isSending || prompt.decision(typed: composer.text) == nil)
                .padding(.bottom, 6)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .background(Palette.fill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .opacity(composer.isSending ? 0.5 : 1)
        .padding(.leading, 8 + AgentTile.side + AgentTile.gap)
        .padding(.trailing, 8)
        .padding(.top, 2)
        .padding(.bottom, 6)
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
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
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
    static let side: CGFloat = 28
    static let gap: CGFloat = 11
    let session: AgentSession

    var body: some View {
        AgentMark(tool: session.id.tool, size: 15)
            .frame(width: Self.side, height: Self.side)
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
