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

private extension AgentAnswer {
    var title: String {
        switch self {
        case .allowed: "Allowed"
        case .denied: "Denied"
        case .approved: "Approved"
        case .sentBack: "Sent back"
        case .replied: "Replied"
        }
    }

    var glyph: Glyph { self == .denied ? .close : .check }
}

struct AgentPage: View {
    let agents: AgentBoard
    let send: (NotchEvent) -> Void

    /// While the user writes to one agent, the rest of the page steps back.
    private func recedes(_ id: AgentSessionID?) -> Bool { agents.composer.map { $0.session != id } ?? false }

    var body: some View {
        let groups = agents.groups
        if groups.isEmpty {
            Text("No agents running")
                .font(.label(12))
                .foregroundStyle(Palette.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                ScrollViewReader { scroller in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: AgentListMetrics.groupGap) {
                            ForEach(groups) { group in
                                VStack(alignment: .leading, spacing: 0) {
                                    header(group.kind)
                                        .frame(height: AgentListMetrics.header)
                                        .recede(recedes(nil))
                                    ForEach(group.entries) { entry in
                                        let session = entry.session
                                        let composer = agents.composer?.session == session.id ? agents.composer : nil
                                        AgentRow(session: session, entry: entry, now: .now, stage: stage(of: session),
                                                 dismissable: session.status != .working && !agents.isDismissed(session),
                                                 composer: composer, send: send)
                                            .frame(height: AgentListMetrics.row(session, composer: composer))
                                            .recede(recedes(session.id))
                                            .transition(.blurReplace)
                                        if let composer, let question = session.question(at: composer) {
                                            ForEach(Array(question.choices.enumerated()), id: \.element.label) { place, choice in
                                                ChoiceRow(choice: choice) { pick(choice, of: question, in: composer) }
                                                    .frame(height: AgentListMetrics.choice)
                                                    .padding(.leading, AgentTile.textInset - 8)
                                                    .disabled(composer.isSending)
                                                    .transition(HandOver(delay: 0.1 + 0.04 * Double(place)))
                                            }
                                        }
                                        if let composer, let prompt = agents.prompt(of: session) {
                                            // choices above the field push the next row further
                                            let clearing = session.question(at: composer)?.choices.isEmpty == false ? 0.22 : 0.07
                                            ReplyField(session: session, prompt: prompt, composer: composer, send: send)
                                                .padding(.top, 6)
                                                .padding(.bottom, 4)
                                                .padding(.leading, AgentTile.textInset)
                                                .padding(.trailing, 8)
                                                .transition(HandOver(delay: clearing))
                                            Rectangle()
                                                .fill(composer.text.isEmpty ? Palette.unlit : Palette.secondary)
                                                .frame(height: 1)
                                                .transition(DrawnLine(margins: EdgeInsets(top: 0, leading: AgentTile.textInset, bottom: 0, trailing: 8), delay: clearing))
                                            Color.clear
                                                .frame(height: 9)
                                                .id(Self.replyEnd)
                                        }
                                        ForEach(entry.shown) { child in
                                            SubagentRow(session: child, now: .now,
                                                        dismissable: child.status.needsInput && !agents.isDismissed(child),
                                                        open: { send(.agentActivated(child.id)) },
                                                        dismiss: { send(.agentDismissed(child.id)) })
                                                .frame(height: AgentListMetrics.subagent)
                                                .recede(recedes(child.id))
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
                        .animation(Motion.swap, value: agents.composer?.answers)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: agents.composer?.session) { _, session in
                        guard session != nil else { return }
                        // the field is laid out after this change
                        Task { withAnimation(Motion.swap) { scroller.scrollTo(Self.replyEnd) } }
                    }
                }
            }
        }
    }

    private static let replyEnd = "reply end"

    private func stage(of session: AgentSession) -> AgentRow.Stage {
        if let answer = agents.answer(to: session) { return .answered(answer) }
        guard let prompt = agents.prompt(of: session) else { return .idle }
        if agents.isSending(session) { return .sending }
        guard let composer = agents.composer, composer.session == session.id else { return .asking(prompt) }
        return .writing(prompt, canSend: prompt.decision(typed: composer.text) != nil,
                        hasMore: composer.answers.count + 1 < session.questions.count)
    }

    /// One choice answers the question. Where several may be given, each goes into the line to be sent together.
    private func pick(_ choice: AgentQuestion.Choice, of question: AgentQuestion, in composer: AgentReplyComposer) {
        guard question.takesSeveral else { return send(.agentReplySubmit(choice.label)) }
        var picked = composer.text.split(separator: ", ").map(String.init)
        if let place = picked.firstIndex(of: choice.label) { picked.remove(at: place) } else { picked.append(choice.label) }
        send(.agentReplyTextChanged(picked.joined(separator: ", ")))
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

    /// Its one line has room for the command or for what it is about. To allow it, the command.
    private var line: String { session.status == .permission ? session.toolDetail ?? session.summary : session.summary }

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
                        Text(line)
                            .font(.system(size: 11, design: line == session.toolDetail ? .monospaced : .default))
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
            .accessibilityLabel("\(session.name ?? "Subagent"), \(session.status.rawValue), \(line)")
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

private extension View {
    func recede(_ isBehind: Bool) -> some View {
        opacity(isBehind ? 0.32 : 1).animation(.easeOut(duration: 0.28), value: isBehind)
    }
}

/// An answer in a row, as a word. The main one is lit; the other lights up under the pointer.
private struct WordButton: View {
    let title: String
    var isMain = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.label(12, isMain ? .semibold : .medium))
                .foregroundStyle(!isEnabled ? Palette.unlit : isMain || hovering ? Palette.ink : Palette.tertiary)
                .padding(.horizontal, 8)
                .fixedSize()
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1.05))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.2), value: isEnabled)
    }
}

private struct AgentRow: View {
    let session: AgentSession
    let entry: AgentEntry
    let now: Instant
    let stage: Stage
    let dismissable: Bool
    let composer: AgentReplyComposer?
    let send: (NotchEvent) -> Void
    @State private var hovering = false

    /// How far the user is with what the agent asks.
    enum Stage: Equatable {
        case idle
        case asking(AgentPrompt)
        case writing(AgentPrompt, canSend: Bool, hasMore: Bool)
        case sending
        case answered(AgentAnswer)

        /// What the row's words change with. Typing is not a change.
        var step: Int {
            switch self {
            case .idle: 0
            case .asking: 1
            case .writing: 2
            case .sending: 3
            case .answered: 4
            }
        }
    }

    /// A prompt that can be answered here goes away when it is answered, or when its app takes it back.
    private var showsDismiss: Bool { dismissable && stage == .idle }

    private func open() { send(.agentActivated(session.id)) }

    private var about: String { session.about(at: composer) }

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
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.fill.opacity(hovering && stage.step != 2 ? 1 : 0)))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(Motion.swap, value: stage.step)
        .animation(Motion.swap, value: about)
        .animation(Motion.swap, value: composer?.error)
    }

    private var row: some View {
        let command = session.status == .permission ? session.toolDetail : nil
        return Button(action: open) {
            HStack(spacing: AgentTile.gap) {
                AgentTile(session: session, stage: stage)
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
                    if let text = composer?.error ?? (about.isEmpty ? nil : about) {
                        Text(text)
                            .font(.system(size: 11))
                            .foregroundStyle(session.status == .failed || composer?.error != nil ? Palette.accent
                                : composer != nil && command == nil ? Palette.ink : Palette.secondary)
                            .lineLimit(command == nil ? (composer == nil ? 2 : 10) : 1)
                            .id("\(composer != nil) \(text)")
                            .transition(HandOver())
                    }
                    if let command, composer?.error == nil || about.isEmpty == false {
                        Text(command)
                            .font(.system(size: 11, design: .monospaced))
                            // both ends of a command matter to whoever allows it
                            .truncationMode(.middle)
                            .foregroundStyle(about.isEmpty ? Palette.secondary : Palette.tertiary)
                    }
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

    private var trailing: some View {
        // the words of one step give way to the next in the same place
        ZStack(alignment: .trailing) { words.id(stage.step).transition(HandOver()) }
    }

    @ViewBuilder
    private var words: some View {
        switch stage {
        case .asking(let prompt):
            HStack(spacing: 4) {
                switch prompt {
                case .permission:
                    WordButton(title: "Deny") { send(.agentReplyBegin(session.id)) }
                    WordButton(title: "Allow", isMain: true) { send(.agentReplySend(session.id, .allow)) }
                case .plan:
                    WordButton(title: "Revise") { send(.agentReplyBegin(session.id)) }
                    WordButton(title: "Approve", isMain: true) { send(.agentReplySend(session.id, .allow)) }
                case .question:
                    WordButton(title: "Reply", isMain: true) { send(.agentReplyBegin(session.id)) }
                }
            }
            .padding(.trailing, -8)
        case .writing(let prompt, let canSend, let hasMore):
            HStack(spacing: 4) {
                WordButton(title: "Cancel") { send(.agentReplyCancel) }
                WordButton(title: prompt == .permission ? "Deny" : hasMore ? "Next" : "Send", isMain: true) {
                    if let composer { send(.agentReplySubmit(composer.text)) }
                }
                .disabled(!canSend)
            }
            .padding(.trailing, -8)
        case .sending:
            EmptyView()
        case .answered(let answer):
            Text(answer.title)
                .font(.label(12))
                .foregroundStyle(Palette.tertiary)
                .fixedSize()
        case .idle:
            // Opens the app like the rest of the row. Apart from it so the subagent count can sit between.
            Button(action: open) {
                let opens = session.status.needsInput && session.host != nil
                Text(opens ? "Open" : session.elapsed(at: now))
                    .font(opens ? .label(12) : .label(11).monospacedDigit())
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

/// An answer the agent suggests, and what it would mean.
private struct ChoiceRow: View {
    let choice: AgentQuestion.Choice
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(choice.label)
                    .font(.label(12, .medium))
                    .foregroundStyle(Palette.ink)
                if let detail = choice.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(hovering ? Palette.secondary : Palette.tertiary)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.fill.opacity(hovering ? 1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(Touch(hoverScale: 1))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Where the user writes an answer: straight onto the page, under the row's own text. It grows with
/// what is written, up to three lines.
private struct ReplyField: View {
    private static let line: CGFloat = 15
    let session: AgentSession
    let prompt: AgentPrompt
    let composer: AgentReplyComposer
    let send: (NotchEvent) -> Void
    @State private var height = Self.line

    private var placeholder: String {
        switch prompt {
        case .permission: "What to do instead (optional)"
        case .plan: "What to change"
        case .question: session.question(at: composer)?.choices.isEmpty == false ? "Or something else" : "Your answer"
        }
    }

    private func submit() {
        send(.agentReplySubmit(composer.text))
    }

    var body: some View {
        ComposerTextView(
            text: Binding(get: { composer.text }, set: { send(.agentReplyTextChanged($0)) }),
            isEditable: !composer.isSending,
            onSubmit: submit,
            onCancel: { send(.agentReplyCancel) },
            onResize: { height = min(max($0, Self.line), 3 * Self.line) }
        )
        .overlay(alignment: .topLeading) {
            if composer.text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.tertiary)
                    .allowsHitTesting(false)
                    .transition(.blurReplace)
            }
        }
        .frame(height: height)
        .animation(Motion.swap, value: height)
        .animation(.easeOut(duration: 0.15), value: composer.text.isEmpty)
    }
}

private struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void
    /// The height of the laid-out text.
    let onResize: (CGFloat) -> Void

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
        textView.onResize = { context.coordinator.parent.onResize($0) }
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
    var onResize: (CGFloat) -> Void = { _ in }
    private var reported: CGFloat = 0
    private var focusedOnce = false

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard let container = textContainer, let manager = layoutManager else { return }
        manager.ensureLayout(for: container)
        let height = manager.usedRect(for: container).height.rounded(.up)
        guard height != reported else { return }
        reported = height
        // not during the layout pass that found it
        DispatchQueue.main.async { [weak self] in self?.onResize(height) }
    }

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
    /// Where a row's text starts.
    static let textInset = 8 + side + gap
    let session: AgentSession
    let stage: AgentRow.Stage

    var body: some View {
        AgentMark(tool: session.id.tool, size: 15)
            .frame(width: Self.side, height: Self.side)
            .background(Palette.fillHover, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                badge
                    .frame(width: 13, height: 13)
                    .background(Circle().fill(.black).padding(-2))
                    .offset(x: 5, y: 5)
            }
    }

    /// The orange mark turns into the dial while the answer travels, then a white one is drawn.
    private var badge: some View {
        ZStack {
            switch stage {
            case .sending:
                WorkingDial(size: 12).transition(.blurReplace)
            case .answered(let answer):
                Circle()
                    .fill(Palette.ink)
                    .overlay(DrawnGlyph(glyph: answer.glyph, size: 8.5, pen: 2.4).foregroundStyle(.black))
                    .transition(.scale(0.4).combined(with: .opacity))
            default:
                StatusBadge(status: session.status).transition(.scale(0.4).combined(with: .opacity))
            }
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
