import AppKit
import NotchedCore

/// Setup from the right-click menu. It shows the dialogs `HookSetup` words, and runs what the user
/// picks. Nothing is written before that.
@MainActor
final class SetupMenu {
    private let options: ShellOptions
    private var isAsking = false

    init(options: ShellOptions) {
        self.options = options
    }

    func setUpAgents() {
        guard !isAsking else { return }
        isAsking = true
        Task {
            await askAboutHooks()
            isAsking = false
        }
    }

    private func askAboutHooks() async {
        let script = HookScript(environment: options.hooksEnvironment)
        let setup = HookSetup(listing: await script.run(["list"]), home: options.hooksEnvironment["HOME"] ?? "")
        guard let action = setup.action(for: await options.ask(setup.question)) else { return }
        // by name, so an agent that was not in the dialog is never changed
        let run = await script.run([action.rawValue] + setup.agents.map(\.rawValue))
        _ = await options.ask(setup.result(of: action, run))
    }
}

/// The app's own copy of `Scripts/agent-hooks.sh`, run with the helper from the same app, wherever that is.
private struct HookScript {
    let environment: [String: String]

    func run(_ arguments: [String]) async -> HookRun {
        await withCheckedContinuation { done in
            // it can wait: macOS may ask the user about a folder a linked settings file is in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: runNow(arguments)) }
        }
    }

    private func runNow(_ arguments: [String]) -> HookRun {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = [Bundle.main.bundlePath + "/Contents/Resources/agent-hooks.sh"] + arguments
        process.environment = environment.merging([
            "NOTCHED_APP": Bundle.main.bundlePath,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", // macOS's own jq
        ]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return HookRun(succeeded: false, output: "", error: error.localizedDescription)
        }
        // in this order, because the errors are too short to fill their pipe
        let printed = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        let error = (try? errors.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return HookRun(succeeded: process.terminationStatus == 0, output: String(decoding: printed, as: UTF8.self),
                       error: String(decoding: error, as: UTF8.self))
    }
}

extension SetupDialog {
    /// Shows it as a standard alert and returns the button pressed.
    @MainActor
    func run() async -> Button {
        await withCheckedContinuation { pressed in
            // an alert opened from a task holds the main queue, and the timer with it, until it closes
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    NSApp.activate()
                    let response = alert().runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                    pressed.resume(returning: buttons.indices.contains(response) ? buttons[response] : .cancel)
                }
            }
        }
    }

    /// AppKit gives the button named Cancel the Escape key.
    @MainActor
    func alert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button.rawValue) }
        return alert
    }
}
