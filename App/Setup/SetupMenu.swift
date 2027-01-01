import AppKit
import NotchedCore
import Observation
import ServiceManagement

/// The two setup items of the right-click menu, which the welcome tour offers too. It shows the dialogs
/// `HookSetup` and `LoginItem` word, and runs what the user picks. Nothing is written or registered
/// before that.
@MainActor
@Observable
final class SetupMenu {
    /// What macOS answered when the menu last opened or the tour began.
    private(set) var login = LoginItem.off
    @ObservationIgnored private let options: ShellOptions
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var adding: HookSetup?

    init(options: ShellOptions) {
        self.options = options
    }

    func willOpen() {
        let now = options.loginItems.status
        if login != now { login = now }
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
        let setup = await look()
        guard let action = setup.action(for: await options.ask(setup.question)) else { return }
        _ = await options.ask(setup.result(of: action, await run(action, for: setup)))
    }

    /// The agents on this Mac and their files.
    func look() async -> HookSetup {
        HookSetup(listing: await HookScript(environment: options.hooksEnvironment).run(["list"]),
                  home: options.hooksEnvironment["HOME"] ?? "")
    }

    /// By name, so an agent that the user was not shown is never changed.
    private func run(_ action: HookSetup.Action, for setup: HookSetup) async -> HookRun {
        await HookScript(environment: options.hooksEnvironment).run([action.rawValue] + setup.agents.map(\.rawValue))
    }

    /// Adds the hooks once the tour asks for it, and hands back how that went.
    func reflect(_ request: HookSetup?, done: @escaping (HookRun) -> Void) {
        guard request != adding else { return }
        adding = request
        guard let request else { return }
        Task {
            // it takes a moment at most. The rings on screen need one turn to be seen
            async let turn: Void? = try? Task.sleep(for: .seconds(1))
            let run = await run(.install, for: request)
            _ = await turn
            done(run)
            if !run.succeeded { _ = await options.ask(request.result(of: .install, run)) }
        }
    }

    func toggleOpenAtLogin() {
        willOpen()
        guard login != .unavailable else { return }
        let turningOn = login != .on
        var failure: String?
        do {
            if turningOn { try options.loginItems.register() } else { try options.loginItems.unregister() }
        } catch {
            failure = error.localizedDescription
        }
        willOpen()
        guard let problem = login.problem(turningOn: turningOn, error: failure) else { return }
        Task {
            if await options.ask(problem) == .openSettings { options.loginItems.openSettings() }
        }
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

/// Notched's entry among macOS's login items.
@MainActor
protocol LoginItems {
    var status: LoginItem { get }
    func register() throws
    func unregister() throws
    func openSettings()
}

struct SystemLoginItems: LoginItems {
    var status: LoginItem {
        let app = Bundle.main.bundleURL
        let isReadOnly = try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly
        guard LoginItem.canOpenAtLogin(path: app.path, volumeIsReadOnly: isReadOnly ?? false) else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notRegistered, .notFound: return .off
        @unknown default: return .off
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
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
