import Foundation

/// How a run of `agent-hooks.sh` ended, and what it printed.
public struct HookRun: Equatable, Sendable {
    public let succeeded: Bool
    public let output: String
    public let error: String

    public init(succeeded: Bool, output: String, error: String) {
        self.succeeded = succeeded
        self.output = output
        self.error = error
    }
}

/// What `Set Up Coding Agents…` found on this Mac, and what its dialogs say. The script does the work
/// and this reads what it prints, so the app and a checkout change the same files the same way.
public struct HookSetup: Equatable, Sendable {
    /// The raw value is the script's action.
    public enum Action: String, Sendable {
        case install, uninstall
    }

    /// One file an agent reads its hooks from. Antigravity can have several.
    public struct File: Equatable, Sendable {
        public let agent: AgentTool
        public let path: String
        public let hasHooks: Bool
    }

    public let files: [File]
    /// Set when the script could not look.
    private let error: String?
    private let home: String

    /// Reads `agent-hooks.sh list`: agent, `on` or `off`, and file, with tabs between them.
    public init(listing run: HookRun, home: String) {
        self.home = home
        error = run.succeeded ? nil : run.error
        files = !run.succeeded ? [] : run.output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3, let agent = AgentTool(rawValue: String(fields[0])) else { return nil }
            return File(agent: agent, path: String(fields[2]), hasHooks: fields[1] == "on")
        }
    }

    /// Each agent once, in the order the script lists them.
    public var agents: [AgentTool] {
        files.reduce(into: []) { if !$0.contains($1.agent) { $0.append($1.agent) } }
    }

    /// Where Codex keeps which hooks it trusts, beside its hooks.
    private var codexSettings: String? {
        files.first { $0.agent == .codex }.map { ($0.path as NSString).deletingLastPathComponent + "/config.toml" }
    }

    /// Every file that adding the hooks changes, by the short names the user knows.
    public var paths: [String] {
        files.flatMap { [$0.path] + ($0.agent == .codex ? [codexSettings].compactMap(\.self) : []) }.map(short)
    }

    /// What the welcome tour says it will do, before the user agrees to it.
    public var offer: String {
        let codex = agents.contains(.codex)
        guard agents.count > 1 else {
            return codex ? "Adds a hook to Codex and approves it there." : "Adds a hook to \(agents.first?.name ?? "it")."
        }
        return "Adds a hook to each" + (codex ? " and approves it in Codex." : ".")
    }

    /// Whether the hooks still wait for the user in Codex, after a run that added them.
    public func needsReviewInCodex(after run: HookRun) -> Bool {
        agents.contains(.codex) && !run.output.contains("approved the hooks in Codex")
    }

    /// The first dialog. It has Add and Remove only when there is a file to change.
    public var question: SetupDialog {
        if let error {
            return SetupDialog("Could Not Look for Coding Agents", ["Nothing was changed.", said(error)])
        }
        guard !files.isEmpty else {
            let names = AgentTool.allCases.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
            return SetupDialog("No Coding Agents Found", [
                "Notched works with \(names). None of them has a settings folder on this Mac yet.",
                "Run one of them once, then choose Set Up Coding Agents… again.",
            ])
        }
        let list = files.map { "• \($0.agent.name): \(short($0.path))\($0.hasHooks ? " (has the hooks)" : "")" }
        return SetupDialog("Set Up Coding Agents", [
            "Notched can show what your coding agents are doing. Each agent reports to it through hooks, which are entries in the agent’s own settings file.",
            "Found on this Mac, with the files that will change:\n" + list.joined(separator: "\n"),
            codexSettings.map {
                "Codex runs a new hook only once it is trusted. Add Hooks has it trust Notched’s, and no others, in \(short($0))."
            },
            "A backup of each file is saved beside it before it changes. Your own settings and hooks are kept.",
            "Notched keeps short excerpts of your prompts and of what the agents run, on this Mac only. Remove Hooks deletes them.",
        ], buttons: [.addHooks, .removeHooks, .cancel])
    }

    /// What the script does for a button of the first dialog. Nil for one that only closes it, and always
    /// when no agent was found: the script reads no names as every agent.
    public func action(for button: SetupDialog.Button) -> Action? {
        switch button {
        case .addHooks where !files.isEmpty: .install
        case .removeHooks where !files.isEmpty: .uninstall
        default: nil
        }
    }

    /// The second dialog: what the script did.
    public func result(of action: Action, _ run: HookRun) -> SetupDialog {
        let changes = changes(in: run.output)
        guard run.succeeded else {
            return SetupDialog(action == .install ? "Could Not Add Hooks" : "Could Not Remove Hooks", [
                changes.map { "These files were changed before it stopped:\n" + $0 } ?? "No settings file was changed.",
                said(run.error),
            ])
        }
        let changed = changes.map { "Changed:\n" + $0 }
        switch action {
        case .install:
            return SetupDialog(changed == nil ? "Hooks Already Added" : "Hooks Added", [
                changed ?? "Every file already had the hooks, so nothing was changed.",
                needsReviewInCodex(after: run)
                    ? "Codex runs new hooks only after you trust them. Start codex in a terminal, type /hooks, and trust the Notched entries." : nil,
                "If an agent that is already open does not show up in the notch, restart it.",
            ])
        case .uninstall:
            return SetupDialog(changed == nil ? "No Hooks to Remove" : "Hooks Removed", [
                changed ?? "None of the files had Notched’s hooks, so no settings file was changed.",
                changed.map { _ in "Your own settings and hooks were kept. These agents no longer report to Notched." },
                run.output.contains("\ncleared ") ? "The session records Notched had saved, with their excerpts, were deleted." : nil,
            ])
        }
    }

    /// The files the script says it wrote, each with its backup. Nil when it wrote none.
    private func changes(in output: String) -> String? {
        let lines = output.split(separator: "\n")
        func paths(after word: String) -> [String] {
            lines.filter { $0.hasPrefix(word) }.map { String($0.dropFirst(word.count)) }
        }
        let backups = paths(after: "saved ")
        let files = paths(after: "updated ").map { file in
            let backup = backups.first { $0.hasPrefix(file + ".notched-backup-") }
            return "• \(short(file))" + (backup.map { "\nBackup: \(($0 as NSString).lastPathComponent)" } ?? "")
        }
        return files.isEmpty ? nil : files.joined(separator: "\n")
    }

    private func said(_ error: String) -> String {
        let error = error.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: home + "/", with: "~/")
        return error.isEmpty ? "The setup script gave no reason." : "The setup script said:\n" + error
    }

    private func short(_ path: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
